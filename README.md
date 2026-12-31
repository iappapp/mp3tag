# mp3tag

面向 macOS / Windows / Android 的音乐标签编辑器（Flutter 编写，不支持 Web）。
元数据的字节级解析与写回全部由**纯 Dart 自研实现**，零第三方 pub 依赖——只用 Flutter / Dart SDK 自带库。

## 特性

- **多格式读写**：MP3（ID3v2 / ID3v1）、MP4 / M4A、FLAC、APE（APEv2）、WAV、ADTS AAC。
- **完整字段**：标题、艺术家、专辑、日期、音轨（含总数）、流派、注释、专辑艺术家、作曲家、光盘编号（含总数）、合辑。
- **封面编辑**：读取 / 替换 / 删除前封面；JPEG / PNG 原样存取，不转码。
- **批量修改**：Cmd / Ctrl 多选后，“保存”把改动字段应用到全部选中文件。
- **只改元数据区**：音频数据逐字节保留；写回走「同目录临时文件 + 原子替换 + 流式拷贝 + 回读校验」。
- **原生无插件**：文件夹 / 文件选择、Android SAF 存取、macOS 无标题栏窗口与拖动，全部通过自建 MethodChannel 实现。
- **简洁界面**：左侧元信息表单 + 方形封面区，右侧仿系统文件浏览器的文件列表，三个主按钮完成全部操作。

## 支持格式

| 容器 | 扩展名 | 主标签 | 读取 | 写入 | 次要标签与兼容处理 |
|---|---|---|---|---|---|
| MP3 | `.mp3` | ID3v2 | v2.2（升格）/ v2.3 / v2.4 | v2.3 / v2.4（保持原版本，新标签默认 v2.3） | ID3v1 读取兜底、可选同步（`WriteOptions.syncId3v1`）；尾部 APEv2 只读并原样保留；未知帧、加密帧透传 |
| MP4 / M4A | `.mp4` `.m4a` | iTunes `moov/udta/meta/ilst` | ✓ | ✓（重建 `moov` 并修补 `stco` / `co64` 偏移） | 未知 ilst 项（`©lyr`、`----` freeform 等）整项透传；空文件自动补建最小 `meta/hdlr` |
| FLAC | `.flac` | Vorbis Comment + `PICTURE` 块 | ✓ | ✓（优先复用 PADDING） | 旧式 base64 `METADATA_BLOCK_PICTURE` 读取兼容并升格为原生 PICTURE 块；未知元数据块、头部非标准 ID3v2 原样保留 |
| APE | `.ape` | APEv2（兼容读 APEv1） | ✓ | ✓ | 尾部 ID3v1 原样保留；未知项与只读标志保留 |
| WAV | `.wav` | `ID3 ` chunk（完整 ID3v2） | ✓ | ✓（无则追加，原位替换） | `LIST/INFO` 读取兜底与写入镜像，未改动子块写回原始字节、未知子块保留 |
| AAC (ADTS) | `.aac` | 文件头 ID3v2 | ✓ | ✓ | — |

补充说明：

- 多值字段（艺术家 / 作曲家 / 流派）在界面中用 `" / "` 分隔。
- 非前置类型的封面（如 ID3v2 APIC type 0、FLAC PICTURE type 4）也会作为兜底封面显示。
- 首次保存时会自动迁移：仅靠次要标签（ID3v1、RIFF INFO、MP3 尾部 APEv2）显示的文件，先把已有字段复制进新主标签，未改动字段不会丢失。

## 界面

**宽屏（≥ 720dp，macOS / Windows / 平板）**

- 左侧浅灰边栏（`#EEEEEE`，300dp）：元信息表单（标签在上、白底圆角输入框在下）与底部**与边栏等宽的正方形封面区**（无封面时显示光盘占位图标）。
- 右侧白色内容区：顶部三个按钮——**保存**（保存当前文件的变动修改，无修改时置灰）、**添加文件夹**、**添加文件和文件夹**（一次多选文件 / 文件夹混合追加，按路径去重）；下方为仿系统文件浏览器的文件列表（列：文件名、路径、标签、标题、音轨、艺术家）。
  - macOS：Finder 列表样式（白底、`#F5F5F5` 交替行、系统强调蓝选中、表头分隔线与排序箭头）；
  - Windows：资源管理器「详细信息」样式（浅蓝选中 + 细边框、悬停高亮）。
- macOS 为**无标题栏**外观：内容延伸到红绿灯区域，边栏顶部与工具条空白处可拖动窗口。
- 损坏文件在列表中红色显示，悬停可看错误原因；读取失败时表单顶部显示原因。
- 操作结果、未保存询问与错误提示使用对应平台风格的对话框：macOS 仿 NSAlert（浅灰圆角面板 + 应用图标 + 系统蓝默认按钮）、Windows 仿系统消息框（白底正文 + 灰色按钮条 + 默认按钮蓝色描边）、Android 为 Material 3 `AlertDialog`。

**窄屏（< 720dp，Android 手机）**：顶栏图标按钮（保存 / 添加文件夹 / 添加文件和文件夹）+ 紧凑列表（文件名 / 标题 / 艺术家），点按进入详情页（表单 + 方形封面 + 状态栏），返回时处理未保存修改。

**快捷键**

| 操作 | 快捷键 |
|---|---|
| 保存当前修改 | Cmd / Ctrl + S |
| 添加文件夹 | Cmd / Ctrl + O |
| 追加 / 取消多选 | Cmd / Ctrl + 单击 |
| 按文件名排序 | 点击「文件名」列头 |

## 环境要求

- [FVM](https://fvm.app)，Flutter 版本固定在 `.fvmrc`（**3.44.8**）。所有 Flutter / Dart 命令请通过 `fvm` 执行：`fvm flutter …` / `fvm dart …`。
- macOS 12+（Xcode 工程部署目标已设为 12.0）；Windows 10+；Android 7.0+（通过 SAF 访问文件，无需存储权限）。
- 无第三方 pub 依赖：`pubspec.yaml` 仅引用 Flutter / Dart SDK。

## 快速开始

```bash
fvm flutter pub get            # 解析 SDK 依赖
fvm flutter run -d macos       # 运行 macOS 桌面版
fvm flutter build macos        # 构建 macOS 应用
fvm flutter build apk          # 构建 Android APK
```

Windows 请在 Windows 机器上执行 `fvm flutter build windows`。

**启动时自动打开目录**（桌面端快捷入口；macOS 沙箱应用需使用应用可访问的路径）：

```bash
MP3TAG_OPEN_DIR=/path/to/music fvm flutter run -d macos
```

**开发期冒烟工具**（给文件写入演示标签并回读校验）：

```bash
fvm dart run tool/apply_demo.dart /path/to/song.m4a
```

## 测试与质量

```bash
fvm flutter analyze   # 静态检查（零告警）
fvm flutter test      # 58 个测试全部通过
```

| 测试集 | 数量 | 覆盖内容 |
|---|---|---|
| `test/core/` | 45 | 各格式编解码往返、边界与损坏样本、原子写回、封面、字段映射、扫描摘要、迁移与兼容回归 |
| `test/state_test.dart` | 6 | 脏字段状态机、多选批量应用、放弃修改、损坏文件、封面编辑、添加去重 |
| `test/saf_store_test.dart` | 2 | 模拟 Android `mp3tag/storage` 通道：写回后缓存重建、系统清理缓存后自动重拷 |
| `test/widget_test.dart` | 5 | 空状态、加载→编辑→保存→回读、异步选中后表单同步、窄屏详情页、平台风格对话框 |

已完成的实机验证：

- 用 macOS `afconvert` 生成的真实 FLAC / M4A / WAV 编辑全部字段与封面后回读一致，`afinfo` 识别正常，解码音频与原始文件逐字节一致。
- `fvm flutter build macos --debug`、`fvm flutter build apk --debug` 构建成功。
- 未验证项：Windows 原生代码未在 Windows 上编译；Android SAF 流程仅在测试中用模拟通道覆盖，未真机运行。

## 架构

```
┌──────────────────────────── UI 层（Flutter） ────────────────────────────┐
│ HomePage / TagForm / CoverPanel / FileTable / EditorToolbar / TagDetailPage │
└───────────────────────────────┬──────────────────────────────────────────┘
                      TagEditorState（ChangeNotifier）
        选中 / 脏字段 / 表单代次 / 多选批量 / 异步读取与写回（Isolate.run）
┌───────────────────────────────┴──────────────────────────────────────────┐
│ MediaStore：FileSystemStore（桌面 dart:io） / SafStore（Android SAF 缓存副本）│
│ NativeBridge：mp3tag/folder、mp3tag/storage、mp3tag/window（MethodChannel） │
└───────────────────────────────┬──────────────────────────────────────────┘
┌───────────────────────────────┴──────────────────────────────────────────┐
│ core（纯 Dart，不 import Flutter）                                          │
│ TagService.read / apply（写后回读校验）/ scanDirectoryWithTags / scanPathsWithTags │
│ formats/*：ID3v2、ID3v1、MP3/AAC、MP4、FLAC、APEv2、RIFF/WAV 编解码器          │
│ fields：TagField ↔ 各标签帧映射与兜底读取；binio / encodings / genres / covers │
└──────────────────────────────────────────────────────────────────────────┘
```

关键设计：

- **统一模型**：`MediaFile`（容器 + 多个 `TagInstance`）→ `TagFrame`（`TextValue` / `CommentValue` / `PictureValue` / `BinaryValue`）；无法结构化解析的帧 / 项以原始字节透传，写回时原样保留。
- **写回事务**：同目录临时文件 → 流式拷贝（1MiB 缓冲）→ 原子替换（Windows 失败时退化为 `.bak` 三步替换）→ 回读校验，字段不一致则返回失败报告。
- **异步与竞态**：读取与写回在 `Isolate.run` 中执行；用 `_loadToken` 丢弃过期的选中结果，值写入后才递增 `formGeneration` 同步表单控制器。
- **存储抽象**：引擎永远只面对本地文件路径；Android 端由 SAF 通道把文档拷入应用缓存，编辑后写回原文档。

## 目录结构

```
lib/
  core/                     # 纯 Dart 引擎（不 import flutter，可独立测试）
    model.dart              # TagKind / TagFrame / TagInstance / MediaFile / CoverArt
    fields.dart             # TagField 与各标签类型的字段↔帧映射（含文件级读取兜底）
    tag_service.dart        # 唯一入口：read / apply（写后回读校验）/ 目录与混合路径扫描
    binio.dart              # ByteReader/Writer、syncsafe、原子替换、流拷贝、路径辅助
    encodings.dart          # UTF-16（BOM）、CP1252、Latin-1 有损编码
    genres.dart             # ID3v1 流派表 + TCON 归一化
    covers.dart             # 图片魔数 / 尺寸解析 / 校验
    errors.dart             # CorruptFile / UnsupportedFile / ReadOnlyFile / WriteFailed
    formats/
      id3v2.dart id3v1.dart mp3.dart mp4.dart flac.dart apev2.dart riff_wav.dart
  app/
    state/tag_editor_state.dart   # ChangeNotifier 状态机
    ui/                           # HomePage / TagForm / CoverPanel / FileTable /
                                  # EditorToolbar / TagDetailPage / dialogs / palette
    platform/native_bridge.dart   # MethodChannel 封装
    platform/store.dart           # MediaStore：桌面 ↔ Android SAF
  main.dart
macos/Runner/MainFlutterWindow.swift  # 无标题栏窗口 + NSOpenPanel + 窗口拖动
windows/runner/flutter_window.cpp     # IFileOpenDialog 通道（含多选文件）
android/.../MainActivity.kt           # SAF 通道（scanTree / pickDocuments / copyToCache / writeBack）
test/                         # core 单元测试、状态层测试、SAF 模拟测试、widget 测试
tool/apply_demo.dart          # 开发期冒烟工具
```

## 平台说明

- **macOS**：沙箱应用，entitlements 含 `com.apple.security.files.user-selected.read-write`；`fullSizeContentView` + 透明标题栏实现无标题栏外观，空白区域通过 `mp3tag/window` 通道调用 `performDrag` 拖动窗口；`NSOpenPanel` 选择文件夹 / 多选文件与文件夹 / 封面图片。
- **Windows**：`IFileOpenDialog`（`FOS_PICKFOLDERS` 选目录；“添加文件和文件夹”用 `FOS_ALLOWMULTISELECT` 多选文件——Windows 原生对话框无法在同一个对话框中同时选择文件和文件夹，文件夹请用“添加文件夹”）；原子替换失败时自动退化为 `.bak` 三步替换。
- **Android**：`ACTION_OPEN_DOCUMENT_TREE` 选择目录并持久化授权；“添加文件和文件夹”为 `ACTION_OPEN_DOCUMENT` 多选音频文档（`EXTRA_ALLOW_MULTIPLE`）。写回成功后原生侧删除缓存副本，`SafStore` 将条目重置为未就绪，下次读取前自动重新从 SAF 文档拷入最新内容。

## 已知限制

- 不支持分片 MP4（`moof`）、加密 MP4、RF64 / 超过 4GB 的 WAV——会明确报错，不做静默降级。
- MP3 尾部 APEv2 标签只读并原样保留，不提供编辑。
- WAV 的 RIFF INFO 仅镜像可用 CP1252 表示的字段；无法表示的字段只写入 `ID3 ` chunk。
- ID3v1 同步写入（`WriteOptions.syncId3v1`）目前仅作为核心 API 提供，界面默认保留原 ID3v1 字节。
- 界面仅提供中文；应用图标源文件为根目录 `AppIcon.icns`（最高 256px，macOS 512/1024 为高质量放大）。

## 设计文档

架构取舍、字段映射表、各容器编解码细节、写回事务与测试策略见 [DESIGN.md](DESIGN.md)。
