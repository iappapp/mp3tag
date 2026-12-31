import 'package:flutter/material.dart';

import '../state/tag_editor_state.dart';

/// 有未应用的修改时询问：'apply' / 'discard' / 'cancel'（null 也视为取消）。
Future<String?> showDirtyDialog(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('有未应用的修改'),
      content: const Text('当前文件有尚未写回的修改，如何处理？'),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop('cancel'), child: const Text('取消')),
        TextButton(onPressed: () => Navigator.of(ctx).pop('discard'), child: const Text('放弃修改')),
        FilledButton(onPressed: () => Navigator.of(ctx).pop('apply'), child: const Text('应用修改')),
      ],
    ),
  );
}

Future<void> showSummaryDialog(BuildContext context, ApplySummary summary) {
  final cs = Theme.of(context).colorScheme;
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(summary.allOk ? '写入完成' : '写入完成（有失败）'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('成功 ${summary.ok} 个，失败 ${summary.failed} 个'),
            if (summary.errors.isNotEmpty) ...[
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final e in summary.errors)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text('• $e', style: TextStyle(color: cs.error)),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('好的')),
      ],
    ),
  );
}
