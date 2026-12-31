import 'dart:io' show Platform;

import 'package:flutter/material.dart';

/// 当前运行平台的界面风格：macOS / Windows / 其它（Android，Material）。
enum UiPlatform { macos, windows, material }

UiPlatform uiPlatform() {
  if (Platform.isMacOS) return UiPlatform.macos;
  if (Platform.isWindows) return UiPlatform.windows;
  return UiPlatform.material;
}

/// 仿 macOS 系统外观的配色（对照参考图取色）。
class AppColors {
  AppColors._();

  /// 左侧边栏底色。
  static const Color sidebar = Color(0xFFEEEEEE);

  /// 封面占位方块底色（比边栏略亮）。
  static const Color coverBg = Color(0xFFF5F5F5);

  /// 光盘占位图标颜色。
  static const Color disc = Color(0xFFE1E1E1);

  /// 边栏与右侧内容之间的分隔线。
  static const Color divider = Color(0xFFD6D6D6);

  /// 文件列表交替行底色。
  static const Color stripe = Color(0xFFF5F5F5);

  /// 表头底边与列分隔线。
  static const Color headerBorder = Color(0xFFE3E3E3);

  /// 输入框填充与描边。
  static const Color inputFill = Color(0xFFFDFDFD);
  static const Color inputBorder = Color(0xFFD6D6D6);

  /// 主要文字与次要文字。
  static const Color ink = Color(0xFF1D1D1F);
  static const Color inkSecondary = Color(0xFF6E6E73);

  /// 工具条图标/按钮描边/禁用态。
  static const Color icon = Color(0xFF4A4A4C);
  static const Color pillBorder = Color(0xFFE2E2E2);
  static const Color disabled = Color(0xFFABABAF);

  /// 系统强调蓝（选中行、焦点边框）。
  static const Color accent = Color(0xFF0A64E8);
}
