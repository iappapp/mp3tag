import 'package:flutter/material.dart';

import '../../core/fields.dart';
import '../state/tag_editor_state.dart';
import 'palette.dart';

/// 左侧元信息表单（对照 kid3 参考图）：标签在上、白底圆角输入框在下，
/// 输入框右侧带下拉箭头；年份/音轨/流派一行、光盘编号与合辑一行；
/// 未选中文件时仍显示空表单（只读），改动过的字段以蓝色边框提示。
class TagForm extends StatefulWidget {
  final TagEditorState state;
  const TagForm({super.key, required this.state});

  @override
  State<TagForm> createState() => _TagFormState();
}

class _TagFormState extends State<TagForm> {
  final Map<TagField, TextEditingController> _controllers = {};
  final TextEditingController _commentCtrl = TextEditingController();
  late TagEditorState _state;
  int _syncedGeneration = -1;

  static const List<TagField> _textFields = [
    TagField.title,
    TagField.artist,
    TagField.album,
    TagField.date,
    TagField.track,
    TagField.genre,
    TagField.comment,
    TagField.albumArtist,
    TagField.composer,
    TagField.disc,
  ];

  @override
  void initState() {
    super.initState();
    _state = widget.state;
    for (final f in _textFields) {
      _controllers[f] = TextEditingController();
    }
    _state.addListener(_onStateChanged);
    _syncFromState();
  }

  @override
  void didUpdateWidget(TagForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onStateChanged);
      _state = widget.state;
      _state.addListener(_onStateChanged);
      _syncFromState();
    }
  }

  @override
  void dispose() {
    _state.removeListener(_onStateChanged);
    for (final c in _controllers.values) {
      c.dispose();
    }
    _commentCtrl.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    _syncFromState();
  }

  void _syncFromState() {
    if (_state.formGeneration == _syncedGeneration) return;
    _syncedGeneration = _state.formGeneration;
    for (final e in _controllers.entries) {
      final v = _state.formValues[e.key] ?? '';
      if (e.value.text != v) e.value.text = v;
    }
    final cv = _state.formValues[TagField.comment] ?? '';
    if (_commentCtrl.text != cv) _commentCtrl.text = cv;
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final enabled = state.current != null && !state.busy;

    Widget group(String label, Widget field) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_label(label), field],
        );

    Widget row3(TagField a, String la, TagField b, String lb, TagField c, String lc) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: group(la, _field(a, enabled))),
            const SizedBox(width: 8),
            Expanded(flex: 3, child: group(lb, _field(b, enabled))),
            const SizedBox(width: 8),
            Expanded(flex: 4, child: group(lc, _field(c, enabled))),
          ],
        );

    final compiled = (state.formValues[TagField.compilation] ?? '') == '1';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state.loadError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '无法读取此文件：${state.loadError}',
              style: const TextStyle(fontSize: 12, color: Color(0xFFC62828)),
            ),
          ),
        group('标题', _field(TagField.title, enabled)),
        const SizedBox(height: 8),
        group('艺术家', _field(TagField.artist, enabled)),
        const SizedBox(height: 8),
        group('专辑', _field(TagField.album, enabled)),
        const SizedBox(height: 8),
        row3(TagField.date, '年份', TagField.track, '音轨', TagField.genre, '流派'),
        const SizedBox(height: 8),
        group('注释', _field(TagField.comment, enabled)),
        const SizedBox(height: 8),
        group('专辑艺术家', _field(TagField.albumArtist, enabled)),
        const SizedBox(height: 8),
        group('作曲家', _field(TagField.composer, enabled)),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(flex: 3, child: group('光盘编号', _field(TagField.disc, enabled))),
            const SizedBox(width: 8),
            Expanded(
              flex: 7,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                  children: [
                    Checkbox(
                      key: const ValueKey('field-compilation'),
                      value: compiled,
                      onChanged: enabled
                          ? (v) => state.setField(
                              TagField.compilation, (v ?? false) ? '1' : '')
                          : null,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      fillColor: WidgetStateProperty.resolveWith(
                        (states) => states.contains(WidgetState.selected)
                            ? AppColors.accent
                            : Colors.white,
                      ),
                      side: const BorderSide(color: Color(0xFFC7C7C7)),
                    ),
                    const SizedBox(width: 4),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: enabled
                          ? () => state.setField(
                              TagField.compilation, compiled ? '' : '1')
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          '合辑',
                          style: TextStyle(
                            fontSize: 13,
                            color: enabled ? AppColors.ink : AppColors.disabled,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text(
          '$text:',
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: AppColors.ink,
          ),
        ),
      );

  Widget _field(TagField f, bool enabled) {
    final state = widget.state;
    final ctrl = f == TagField.comment ? _commentCtrl : _controllers[f]!;
    return TextField(
      key: ValueKey('field-${f.name}'),
      controller: ctrl,
      readOnly: !enabled,
      canRequestFocus: enabled,
      onChanged: enabled ? (v) => state.setField(f, v) : null,
      style: const TextStyle(fontSize: 13, color: AppColors.ink),
      cursorColor: AppColors.accent,
      decoration: _decoration(state.dirtyFields.contains(f)),
    );
  }

  InputDecoration _decoration(bool dirty) {
    OutlineInputBorder border(Color c, double w) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(6),
          borderSide: BorderSide(color: c, width: w),
        );
    return InputDecoration(
      isDense: true,
      filled: true,
      fillColor: AppColors.inputFill,
      contentPadding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
      border: border(dirty ? AppColors.accent : AppColors.inputBorder, dirty ? 1.6 : 1),
      enabledBorder:
          border(dirty ? AppColors.accent : AppColors.inputBorder, dirty ? 1.6 : 1),
      focusedBorder: border(AppColors.accent, 1.6),
      disabledBorder: border(AppColors.inputBorder, 1),
      suffixIcon: const Icon(Icons.expand_more, size: 17, color: Color(0xFF8E8E93)),
      suffixIconConstraints: const BoxConstraints(minWidth: 28, minHeight: 28),
    );
  }
}
