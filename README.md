# mp3tag

Flutter 编写的音乐标签编辑器（macOS / Windows / Android，无 Web）。
标签的字节级解析与写入全部用**纯 Dart 自研实现**，零第三方 pub 依赖（只用 Flutter/Dart SDK 自带库）。

- 支持容器：MP3（ID3v2.2/2.3/2.4 读、ID3v2.3/2.4 写、ID3v1 读/可选同步、尾部 APEv2 只读保留）、
  MP4/M4A（`moov/udta/meta/ilst`，自动修补 `stco`/`co64`）、FLAC（Vorbis Comment + PICTURE）、
  APE（APEv2 + 尾部 ID3v1 保留）、WAV（`ID3 ` chunk 主写 + LIST/INFO 读取兜底与镜像）。
- 字段：标题、艺术家、专辑、日期、音轨(含总数)、流派、注释、专辑艺术家、作曲家、光盘编号(含总数)、合辑。
- 封面：读取/替换/删除前封面（JPEG/PNG 原样存取，不转码）。
- 批量：多选后把改动字段应用到全部选中文件（“保存”按钮 / Cmd·Ctrl+S）。
- 界面（对照 kid3 截图还原）：macOS 无标题栏、内容延伸到红绿灯区域；左侧浅灰边栏（#EEEEEE）
  为元信息表单（白底圆角输入框 + 下拉箭头）与底部与边栏等宽的方形封面区（占位光盘图标）；
  右侧白色内容区顶部三个按钮——保存、添加文件夹、添加文件和文件夹，下方是仿系统文件浏览器的
  文件列表（列：文件名、路径、标签、标题、音轨、艺术家；macOS Finder / Windows 资源管理器样式）。
- 只改元数据区：音频数据逐字节保留；写回走「同目录临时文件 + 原子替换 + 回读校验」。

设计文档见 [DESIGN.md](DESIGN.md)。

## 环境

- 使用 [FVM](https://fvm.app)，Flutter 版本固定在 `.fvmrc`（3.44.8）。所有命令都走 `fvm`：
  `fvm flutter …` / `fvm dart …`
- macOS 12+（Xcode 工程部署目标已设为 12.0）；Windows 10+；Android 通过 SAF 访问文件，无需存储权限。

## 常用命令

```bash
fvm flutter pub get          # 仅解析 SDK 依赖
fvm flutter analyze          # 静态检查
fvm flutter test             # core 引擎 + widget + 状态层测试
fvm flutter run -d macos     # 运行桌面版
fvm flutter build macos      # 构建 macOS 应用
fvm flutter build apk        # 构建 Android APK
```

启动时自动打开指定目录（桌面端快捷入口，macOS 上需为应用可访问的路径）：

```bash
MP3TAG_OPEN_DIR=/path/to/music fvm flutter run -d macos
```

开发期冒烟工具（给文件写入演示标签并回读）：

```bash
fvm dart run tool/apply_demo.dart /path/to/song.m4a
```

## 目录

```
lib/
  core/                 # 纯 Dart 引擎（不 import flutter，可单独测试）
    model.dart          # TagKind / TagFrame / TagInstance / MediaFile / CoverArt
    fields.dart         # TagField 与各标签类型的 字段↔帧 映射（含文件级读取兜底）
    binio.dart          # ByteReader/Writer、syncsafe、原子替换、流拷贝、路径辅助
    encodings.dart      # UTF-16(BOM)、CP1252（Dart 只自带 utf8/latin1）
    genres.dart         # ID3v1 流派表 + TCON 归一化
    covers.dart         # 图片魔数/尺寸解析/校验
    tag_service.dart    # 唯一入口：read / apply（写后回读校验）、目录扫描
    formats/
      id3v2.dart id3v1.dart mp3.dart flac.dart mp4.dart apev2.dart riff_wav.dart
  app/
    state/tag_editor_state.dart   # ChangeNotifier 状态机（脏字段、多选、批量、异步 isolate）
    ui/                           # HomePage / TagForm / FileTable / CoverPanel / Toolbar / palette / StatusBar …
    platform/native_bridge.dart   # MethodChannel 封装（mp3tag/folder、mp3tag/storage、mp3tag/window）
    platform/store.dart           # MediaStore：桌面 dart:io ↔ Android SAF
  main.dart
macos/Runner/MainFlutterWindow.swift   # 无标题栏窗口 + NSOpenPanel 通道 + 窗口拖动
windows/runner/flutter_window.cpp      # IFileOpenDialog 通道（含多选文件）
android/.../MainActivity.kt            # SAF 通道（scanTree / pickDocuments / copyToCache / writeBack）
test/                   # core 单元测试（合成夹具）、多选/批量状态测试、widget 测试
tool/apply_demo.dart    # 开发期冒烟工具
```

## 平台说明

- **macOS**：沙箱应用，entitlements 已加 `com.apple.security.files.user-selected.read-write`；
  `fullSizeContentView` + 透明标题栏（无标题栏外观），空白区域可拖动窗口；
  通过 `NSOpenPanel` 选择文件夹（添加文件夹）/ 多选文件与文件夹（添加文件和文件夹）/ 图片。
- **Windows**：`IFileOpenDialog`（`FOS_PICKFOLDERS` 选目录；“添加文件和文件夹”用 `FOS_ALLOWMULTISELECT`
  多选文件——Windows 原生对话框不能在同一个对话框里同时选文件和文件夹，文件夹请用“添加文件夹”）；
  原子替换失败时自动退化为 `.bak` 三步替换。
- **Android**：`ACTION_OPEN_DOCUMENT_TREE` 选择目录并持久化授权；“添加文件和文件夹”为 `ACTION_OPEN_DOCUMENT`
  多选音频文档（`EXTRA_ALLOW_MULTIPLE`）；列目录、拷入应用缓存、编辑后写回均由
  `MainActivity.kt` 的 `mp3tag/storage` 通道完成，引擎只面对普通本地文件路径。
- **不支持**：分片 MP4（`moof`）、加密 MP4、RF64/超 4GB WAV —— 会明确报错而不是静默降级。
