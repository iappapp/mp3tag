import 'package:flutter/material.dart';

import '../../core/covers.dart';
import '../state/tag_editor_state.dart';
import 'dialogs.dart';
import 'palette.dart';

/// 左侧底部封面区：宽高一致的正方形，宽度与左侧边栏一致（铺满边栏宽度）。
/// 无封面时显示浅灰底 + 光盘占位图标；有封面时铺满显示；右上角小按钮导入/删除。
class CoverPanel extends StatelessWidget {
  final TagEditorState state;
  const CoverPanel({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final cover = state.cover;
    final hasCurrent = state.current != null;
    final enabled = hasCurrent && !state.busy;

    return AspectRatio(
      aspectRatio: 1,
      child: ColoredBox(
        color: AppColors.coverBg,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (cover != null && cover.data.isNotEmpty)
              Image.memory(
                cover.data,
                key: ValueKey(cover.data),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) => _placeholder(),
              )
            else
              _placeholder(),
            if (cover != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  color: Colors.white.withValues(alpha: 0.8),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Text(
                    state.coverChanged
                        ? '待写入 · ${describeCover(cover.data)}'
                        : describeCover(cover.data),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: AppColors.inkSecondary),
                  ),
                ),
              ),
            if (hasCurrent)
              Positioned(
                top: 8,
                right: 8,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _miniButton(
                      icon: Icons.add_photo_alternate_outlined,
                      tooltip: '导入封面（JPEG / PNG）',
                      onPressed: enabled ? () => _import(context) : null,
                    ),
                    const SizedBox(width: 6),
                    _miniButton(
                      icon: Icons.delete_outline,
                      tooltip: '删除封面',
                      onPressed: enabled && cover != null ? () => state.setCover(null) : null,
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _placeholder() => LayoutBuilder(
        builder: (context, constraints) {
          final side = constraints.maxWidth * 0.56;
          return Center(
            child: SizedBox(
              width: side,
              height: side,
              child: CustomPaint(painter: _DiscPainter()),
            ),
          );
        },
      );

  Widget _miniButton({
    required IconData icon,
    required String tooltip,
    VoidCallback? onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      style: IconButton.styleFrom(
        backgroundColor: Colors.white.withValues(alpha: 0.9),
        foregroundColor: AppColors.icon,
        disabledBackgroundColor: Colors.white.withValues(alpha: 0.55),
        disabledForegroundColor: AppColors.disabled,
        side: const BorderSide(color: AppColors.pillBorder),
        minimumSize: const Size(30, 30),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }

  Future<void> _import(BuildContext context) async {
    final bytes = await state.pickCoverBytes();
    if (bytes == null) return;
    final err = state.importCoverBytes(bytes);
    if (err != null && context.mounted) {
      await showMessageDialog(context, title: '无法导入封面', message: err);
    }
  }
}

/// 光盘占位图标：浅灰圆盘 + 右上扇形缺口（露出底色与同心弧线）+ 中心孔。
class _DiscPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    final disc = Paint()
      ..color = AppColors.disc
      ..isAntiAlias = true;
    final bg = Paint()
      ..color = AppColors.coverBg
      ..isAntiAlias = true;

    canvas.drawCircle(c, r, disc);

    const start = -1.25;
    const sweep = 0.95;
    final wedge = Path()
      ..moveTo(c.dx, c.dy)
      ..arcTo(Rect.fromCircle(center: c, radius: r), start, sweep, false)
      ..close();
    canvas.drawPath(wedge, bg);

    final ring = Paint()
      ..color = AppColors.disc
      ..style = PaintingStyle.stroke
      ..strokeWidth = r * 0.085
      ..isAntiAlias = true;
    for (final f in [0.30, 0.50, 0.70, 0.90]) {
      canvas.drawArc(Rect.fromCircle(center: c, radius: r * f), start, sweep, false, ring);
    }

    canvas.drawCircle(c, r * 0.15, bg);
    canvas.drawCircle(
      c,
      r * 0.24,
      Paint()
        ..color = AppColors.disc
        ..style = PaintingStyle.stroke
        ..strokeWidth = r * 0.05
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _DiscPainter oldDelegate) => false;
}
