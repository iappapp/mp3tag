import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../state/tag_editor_state.dart';
import 'palette.dart';

/// 平台风格对话框：
/// - macOS：仿 NSAlert（浅灰圆角面板、应用图标在左、标题加粗、默认按钮系统蓝）；
/// - Windows：仿系统消息框（白底正文 + 灰色按钮条、默认按钮蓝色描边）；
/// - Android：Material 3 `AlertDialog`。
///
/// 有未应用的修改时询问：'apply' / 'discard' / 'cancel'（null 也视为取消）。
Future<String?> showDirtyDialog(BuildContext context) {
  final platform = uiPlatform();
  const title = '有未应用的修改';
  const message = '当前文件有尚未写回的修改，如何处理？';
  return showDialog<String>(
    context: context,
    barrierColor: _barrierColor(platform),
    builder: (ctx) {
      switch (platform) {
        case UiPlatform.macos:
          return _MacAlert(
            title: title,
            message: message,
            actions: [
              _AlertAction('取消', () => Navigator.of(ctx).pop('cancel')),
              _AlertAction('放弃修改', () => Navigator.of(ctx).pop('discard')),
              _AlertAction('应用修改', () => Navigator.of(ctx).pop('apply'), primary: true),
            ],
          );
        case UiPlatform.windows:
          return _WindowsAlert(
            title: title,
            message: message,
            actions: [
              _AlertAction('应用修改', () => Navigator.of(ctx).pop('apply'), primary: true),
              _AlertAction('放弃修改', () => Navigator.of(ctx).pop('discard')),
              _AlertAction('取消', () => Navigator.of(ctx).pop('cancel')),
            ],
          );
        case UiPlatform.material:
          return AlertDialog(
            title: const Text(title),
            content: const Text(message),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop('cancel'), child: const Text('取消')),
              TextButton(
                  onPressed: () => Navigator.of(ctx).pop('discard'), child: const Text('放弃修改')),
              FilledButton(
                  onPressed: () => Navigator.of(ctx).pop('apply'), child: const Text('应用修改')),
            ],
          );
      }
    },
  );
}

Future<void> showSummaryDialog(BuildContext context, ApplySummary summary) {
  final platform = uiPlatform();
  final title = summary.allOk ? '写入完成' : '写入完成（有失败）';
  final message = '成功 ${summary.ok} 个，失败 ${summary.failed} 个';
  return showDialog<void>(
    context: context,
    barrierColor: _barrierColor(platform),
    builder: (ctx) {
      switch (platform) {
        case UiPlatform.macos:
          return _MacAlert(
            title: title,
            message: message,
            details: summary.errors,
            actions: [_AlertAction('好', () => Navigator.of(ctx).pop(), primary: true)],
          );
        case UiPlatform.windows:
          return _WindowsAlert(
            title: title,
            message: message,
            details: summary.errors,
            actions: [_AlertAction('确定', () => Navigator.of(ctx).pop(), primary: true)],
          );
        case UiPlatform.material:
          final cs = Theme.of(ctx).colorScheme;
          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(message),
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
          );
      }
    },
  );
}

/// 普通提示框（如封面导入失败）。
Future<void> showMessageDialog(BuildContext context, {required String title, required String message}) {
  final platform = uiPlatform();
  return showDialog<void>(
    context: context,
    barrierColor: _barrierColor(platform),
    builder: (ctx) {
      switch (platform) {
        case UiPlatform.macos:
          return _MacAlert(
            title: title,
            message: message,
            actions: [_AlertAction('好', () => Navigator.of(ctx).pop(), primary: true)],
          );
        case UiPlatform.windows:
          return _WindowsAlert(
            title: title,
            message: message,
            actions: [_AlertAction('确定', () => Navigator.of(ctx).pop(), primary: true)],
          );
        case UiPlatform.material:
          return AlertDialog(
            title: Text(title),
            content: Text(message),
            actions: [
              FilledButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('好的')),
            ],
          );
      }
    },
  );
}

Color _barrierColor(UiPlatform platform) =>
    platform == UiPlatform.macos ? const Color(0x2E000000) : const Color(0x40000000);

class _AlertAction {
  final String label;
  final VoidCallback onPressed;
  final bool primary;
  const _AlertAction(this.label, this.onPressed, {this.primary = false});
}

VoidCallback? _primaryAction(List<_AlertAction> actions) {
  for (final a in actions) {
    if (a.primary) return a.onPressed;
  }
  return actions.isEmpty ? null : actions.first.onPressed;
}

/// 回车触发默认按钮（Esc 由 Dialog 路由默认处理）。
Widget _withEnterShortcut(List<_AlertAction> actions, Widget child) {
  final primary = _primaryAction(actions);
  return CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.enter): () => primary?.call(),
      const SingleActivator(LogicalKeyboardKey.numpadEnter): () => primary?.call(),
    },
    child: Focus(autofocus: true, child: child),
  );
}

// ---------------------------------------------------------------------------
// macOS：NSAlert 风格
// ---------------------------------------------------------------------------

class _MacAlert extends StatelessWidget {
  final String title;
  final String message;
  final List<String> details;
  final List<_AlertAction> actions;

  const _MacAlert({
    required this.title,
    required this.message,
    this.details = const [],
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: _withEnterShortcut(
        actions,
        Container(
          width: 420,
          decoration: BoxDecoration(
            color: const Color(0xFFECECEC),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0x26000000)),
            boxShadow: const [
              BoxShadow(color: Color(0x4D000000), blurRadius: 36, offset: Offset(0, 14)),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _AppGlyph(size: 56),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ink,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          message,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFF3A3A3C),
                            height: 1.4,
                          ),
                        ),
                        if (details.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 140),
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final d in details)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 4),
                                      child: Text(
                                        '• $d',
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Color(0xFFC62828),
                                          height: 1.35,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  for (var i = 0; i < actions.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    _MacButton(action: actions[i]),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MacButton extends StatelessWidget {
  final _AlertAction action;
  const _MacButton({required this.action});

  @override
  Widget build(BuildContext context) {
    const shape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(6)));
    const textStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w500);
    const minSize = Size(0, 28);
    const padding = EdgeInsets.symmetric(horizontal: 16);
    if (action.primary) {
      return FilledButton(
        onPressed: action.onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.accent,
          foregroundColor: Colors.white,
          shape: shape,
          textStyle: textStyle,
          minimumSize: minSize,
          padding: padding,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
        ),
        child: Text(action.label),
      );
    }
    return OutlinedButton(
      onPressed: action.onPressed,
      style: OutlinedButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: AppColors.ink,
        side: const BorderSide(color: Color(0xFFC6C6C6)),
        shape: shape,
        textStyle: textStyle,
        minimumSize: minSize,
        padding: padding,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(action.label),
    );
  }
}

// ---------------------------------------------------------------------------
// Windows：系统消息框风格
// ---------------------------------------------------------------------------

class _WindowsAlert extends StatelessWidget {
  final String title;
  final String message;
  final List<String> details;
  final List<_AlertAction> actions;

  const _WindowsAlert({
    required this.title,
    required this.message,
    this.details = const [],
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(24),
      child: _withEnterShortcut(
        actions,
        Container(
          width: 440,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFFB8B8B8)),
            boxShadow: const [
              BoxShadow(color: Color(0x40000000), blurRadius: 26, offset: Offset(0, 8)),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _AppGlyph(size: 32),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1A1A1A),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            message,
                            style: const TextStyle(
                              fontSize: 13,
                              color: Color(0xFF1A1A1A),
                              height: 1.4,
                            ),
                          ),
                          if (details.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 140),
                              child: SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    for (final d in details)
                                      Padding(
                                        padding: const EdgeInsets.only(bottom: 4),
                                        child: Text(
                                          '• $d',
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: Color(0xFFC42B1C),
                                            height: 1.35,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                color: const Color(0xFFF0F0F0),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    for (var i = 0; i < actions.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      _WinButton(action: actions[i]),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WinButton extends StatelessWidget {
  final _AlertAction action;
  const _WinButton({required this.action});

  @override
  Widget build(BuildContext context) {
    const shape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(3)));
    const textStyle = TextStyle(fontSize: 12.5);
    return OutlinedButton(
      onPressed: action.onPressed,
      style: OutlinedButton.styleFrom(
        backgroundColor: action.primary ? Colors.white : const Color(0xFFF5F5F5),
        foregroundColor: const Color(0xFF1A1A1A),
        side: action.primary
            ? const BorderSide(color: Color(0xFF0078D7), width: 1.6)
            : const BorderSide(color: Color(0xFFADADAD)),
        shape: shape,
        textStyle: textStyle,
        minimumSize: const Size(76, 26),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
      child: Text(action.label),
    );
  }
}

// ---------------------------------------------------------------------------
// 应用图标小徽标（橙黄渐变圆角方块 + 白色对勾），对应 macOS/Windows 弹框左侧图标
// ---------------------------------------------------------------------------

class _AppGlyph extends StatelessWidget {
  final double size;
  const _AppGlyph({required this.size});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _AppGlyphPainter()),
    );
  }
}

class _AppGlyphPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.22));
    final paint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFFFFD84A), Color(0xFFFF8A1F)],
      ).createShader(rect)
      ..isAntiAlias = true;
    canvas.drawRRect(rrect, paint);

    final check = Path()
      ..moveTo(s * 0.27, s * 0.53)
      ..lineTo(s * 0.44, s * 0.69)
      ..lineTo(s * 0.74, s * 0.33);
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = s * 0.105
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    canvas.drawPath(check, stroke);
  }

  @override
  bool shouldRepaint(covariant _AppGlyphPainter oldDelegate) => false;
}
