# mp3tag 设计方案（Flutter / 纯 Dart 原生标签引擎）

**范围**：macOS、Windows、Android 三端（不含 Web）；支持 MP3、MP4/M4A、FLAC、APE(Monkey's Audio)、WAV 的常见标签与封面读写；
标签的字节级解析与写入全部用**纯 Dart 原生实现**，不引入第三方 pub 包；界面保持简单。
内部模型借鉴本地 `kid3/` 源码的 `src/core/tags`（Frame/TaggedFile 模型），字节级格式解析由我们自研替代 kid3 所用的 TagLib。

---

## 1. 结论摘要

- **技术栈**：Flutter + Dart 3。零第三方 pub 依赖，只用 Flutter/Dart SDK 自带库：
  `dart:io`（文件、RandomAccessFile、ZLibCodec）、`dart:typed_data`、`dart:convert`、`flutter/services`（MethodChannel）、
  `ChangeNotifier`/`ListenableBuilder`（状态管理）、`Isolate.run`（后台任务）。
- **引擎独立**：`lib/core/` 是纯 Dart 库（不 import flutter），可单独测试、可搬到 CLI 使用。
- **借鉴 kid3 的内部思想**（`src/core/tags/taggedfile.h` 的 `TagType`、`frame.h` 的 `Frame::Type`/`FieldId`、`pictureframe.cpp`）：
  一个文件挂多个标签实例；帧（Frame）是一等公民；字段 ↔ 帧用映射表解耦；未知帧原样透传；封面统一为一种帧；写回只改元数据区、音频逐字节不动。
- **五种容器五种自研 codec**：ID3v2（含 v2.2 读、ID3v1 兼容）、FLAC（Vorbis Comment + PICTURE）、
  MP4（`moov/udta/meta/ilst`）、APEv2、WAV（RIFF INFO + `ID3 ` chunk）。
- **写回**：一律"同目录临时文件 + 流式拷贝 + 原子替换"，写完可选回读校验。
- **平台差异只在存储适配层**：macOS/Windows 用 `dart:io` 直接按路径读写；Android 通过 SAF 平台通道把文件拷入缓存副本编辑后写回，
  引擎看到的始终是普通 `dart:io` 文件。不引入 `file_picker` 等插件，目录选择用少量平台原生代码 + MethodChannel 实现。

---

## 2. 目标与边界

**功能**
- 容器：MP3、MP4/M4A、FLAC、APE、WAV；扫描过滤 `.mp3 .mp4 .m4a .flac .ape .wav`（`.aac` 尽力而为：文件头 ID3v2）。
- 字段：标题、艺术家、专辑、日期(年)、音轨(含总数)、流派、注释、专辑艺术家、作曲家、光盘编号(含总数)、合辑。
- 封面：读取 / 替换 / 删除前封面（JPEG/PNG，原样存取不转码）。
- 批量：多选后把表单改动应用到全部选中文件；自动编号；批量设值。
- 只改元数据区，音频数据逐字节保留；不转码、不播放。

**非目标**（明确不做，避免范围蔓延）
- 加密/DRM 文件、分片 MP4（`moof`）、RF64 及 >4GB 的 WAV → 拒绝写入并给出明确原因。
- 歌词、评分、ReplayGain 等扩展字段无专门 UI（读到后原样保留）。
- Web 端（`dart:io` + `ZLibCodec` 依赖 IO 平台，这是去掉 Web 的直接收益）。
- 多级撤销栈；只提供"首次写回前可选 .bak 备份"。

---

## 3. 技术选型与依赖策略

| 关注点 | 方案 | 说明 |
|---|---|---|
| UI | Flutter (Material 3) | 单窗口桌面 + 手机自适应；`Image.memory` 原生解码 JPEG/PNG，封面预览无需额外库 |
| 状态管理 | SDK 自带 `ChangeNotifier` + `ListenableBuilder` | 不引入 provider/riverpod/bloc |
| 并发 | `Isolate.run`（`dart:isolate`） | 扫描/读标签/写文件都在后台 isolate，UI 主线程不阻塞 |
| 字节处理 | `Uint8List` / `ByteData` / `Endian` | `sublistView` 零拷贝切片；1MiB 流式缓冲拷贝大区间 |
| 压缩 | `dart:io` 的 `ZLibCodec` | 只用于 ID3v2.4 压缩帧解压 |
| 编码 | `dart:convert` 的 utf8/latin1/base64 + 自写 UTF-16 与 CP1252 | Dart 字符串本身是 UTF-16，UTF-16 编解码近乎免费；CP1252 只需 0x80–0x9F 的 32 项映射表 |
| 目录选择 | 平台通道 + 原生代码 | macOS `NSOpenPanel`（Swift）；Windows `IFileOpenDialog`（C++ runner）；Android `ACTION_OPEN_DOCUMENT_TREE`（Kotlin） |
| Android 文件访问 | SAF（Storage Access Framework）桥 | Kotlin 端用 `ContentResolver`/`DocumentsContract` 列目录、拷入缓存、写回 |
| 测试 | SDK 自带 `flutter_test`；纯 core 另可 `dart run tool/run_checks.dart` | 不装 `test` 包；开发期可用 ffprobe/mutagen/kid3-cli 做对照，不进入运行时 |

**为什么自研而不用 mutagen/TagLib**：需求要求原生；并且"padding 复用、moov 移动后修补 chunk 偏移、未知帧透传、原子写回"这些行为必须完全可控。
kid3 的模型层（`src/core/tags`）值得学，字节层交给 TagLib 的做法（`src/plugins/taglibmetadata/`）正是我们要用 Dart 重写的部分。

---

## 4. 架构

```
┌───────────────────────── Flutter UI (lib/app) ─────────────────────────┐
│ HomePage / TagForm / FileTable / CoverPanel / StatusBar                │
│        │ 事件                                           ▲ ListenableBuilder │
│        ▼                                                │                 │
│ TagEditorState (ChangeNotifier): 文件列表、选中、表单缓冲、脏字段、忙碌态   │
│        │ 调用 (Isolate.run 包装)                                          │
├────────┼──────────────────────────────────────────────────────────────────┤
│        ▼                    纯 Dart 引擎 (lib/core)                        │
│ TagService ── 探测容器(魔数+扩展名) ──► ContainerCodec (按格式分派)          │
│      │                                                   │                 │
│      ├── model.dart / fields.dart (字段↔帧 映射表, 借鉴 kid3 Frame)          │
│      ├── formats/id3v2.dart  id3v1.dart  flac.dart  mp4.dart  apev2.dart   │
│      │            riff_wav.dart  covers.dart                                │
│      └── binio.dart (ByteReader/Writer, syncsafe, 原子写, 流拷贝)            │
├────────────────────────────────────────────────────────────────────────────┤
│ 存储适配层 lib/app/platform：                                               │
│   Desktop: FileSystemStore（dart:io 直接按路径读写，materialize/commit 为空操作）│
│   Android: SafStore（MethodChannel → Kotlin：列目录/拷入缓存/写回）           │
└────────────────────────────────────────────────────────────────────────────┘
```

**目录结构**

```
mp3tag/
├── lib/
│   ├── main.dart
│   ├── core/                      # 纯 Dart，禁止 import 'package:flutter/*'
│   │   ├── model.dart             # TagKind / TagFrame / FrameValue / TagInstance / MediaFile / CoverArt
│   │   ├── fields.dart            # TagField 枚举 + 各标签类型的 FieldBinding 映射表
│   │   ├── binio.dart             # ByteReader/ByteWriter、syncsafe、原子替换、流拷贝
│   │   ├── encodings.dart         # UTF-16(BOM) 编解码、CP1252 表
│   │   ├── genres.dart            # ID3v1 流派表(192项)
│   │   ├── covers.dart            # 图片魔数探测/MIME/尺寸解析(PNG IHDR, JPEG SOF)
│   │   ├── tag_service.dart       # 对外唯一入口：read(path) / apply(path, changes)
│   │   └── formats/
│   │       ├── id3v2.dart  id3v1.dart  flac.dart  mp4.dart  apev2.dart  riff_wav.dart
│   └── app/
│       ├── state/tag_editor_state.dart
│       ├── ui/home_page.dart  toolbar.dart  tag_form.dart  file_table.dart
│       │      cover_panel.dart  status_bar.dart  dialogs.dart
│       └── platform/native_bridge.dart  store.dart  saf_store.dart
├── macos/Runner/  (NSOpenPanel 通道)
├── windows/runner/ (IFileOpenDialog 通道)
├── android/.../MainActivity.kt (SAF 通道)
├── test/           # core 单元测试 + widget 测试 + 夹具
├── tool/           # run_checks.dart, make_fixtures.dart, crosscheck.py(开发期对照)
└── DESIGN.md
```

**核心接口**

```dart
abstract class ContainerCodec {
  ContainerKind get kind;
  bool sniff(Uint8List head);                     // 魔数识别（优先于扩展名）
  MediaFile read(String path);                    // 只读元数据区，O(元数据大小)
  void write(MediaFile model, WriteOptions o);    // 从磁盘现状出发重写，内部原子替换
}

class TagService {
  MediaFile read(String path);
  WriteReport apply(String path, Map<TagField, String> changed, {CoverEdit? cover});
}
```

设计要点：`write` 不接受缓存的偏移量，而是以磁盘当前文件为准重新定位、只把 `MediaFile.tags`（目标帧集合）写回去，避免"读完之后文件被别的程序改过"导致的错位。

---

## 5. 数据模型（借鉴 kid3 的 Frame/Tag 模型）

kid3 在 `src/core/tags/taggedfile.h` 用 `TagType`（TT_Id3v1/TT_Id3v2/TT_Vorbis/TT_Ape/TT_Mp4/TT_Info）区分标签种类，
在 `frame.h` 用 `Frame::Type`（FT_Title/FT_Artist/FT_Album/FT_Comment/FT_Date/FT_Track/FT_Genre/FT_AlbumArtist/FT_Composer/FT_Disc/FT_Compilation…）
描述"语义字段"，用 `Frame::FieldId`（编码、语言、图片类型、MIME、描述……）携带每种格式的附加属性。我们一一对应：

```dart
// lib/core/model.dart —— 纯 Dart
enum TagKind { id3v1, id3v2, vorbis, mp4Ilst, apev2, riffInfo }
enum ContainerKind { mp3, mp4, flac, ape, wav, aacAdts }

sealed class FrameValue {}
class TextValue    extends FrameValue { final List<String> values; }        // 多值用列表，不预先拼接
class CommentValue extends FrameValue { final String lang, desc, text; }
class PictureValue extends FrameValue { final CoverArt cover; }
class BinaryValue  extends FrameValue { final Uint8List data; final int dataType; }

class TagFrame {
  final String id;            // 'TIT2' / 'TITLE' / '©nam'(0xA9+'nam') / 'Artist' / 'INAM'
  final FrameValue value;
  final Map<String, Object?> meta;  // 原始 flags、编码字节、MP4 data type、APE item flags 等（透传与保真用）
}

class TagInstance {
  final TagKind kind;
  final String version;       // '2.2' | '2.3' | '2.4' | '2000' | '1' | ''
  final List<TagFrame> frames; // 保序；未知帧也在里面
}

class CoverArt { final Uint8List data; final String mime; final int pictureType; final String description; }

class MediaFile {
  final String path;
  final ContainerKind container;
  final List<TagInstance> tags;   // 按优先级：主标签在前
  final List<String> warnings;
}
```

**读写规则**
- 读取：每个 codec 把原始帧完整解析成 `TagFrame` 列表，**不认识的帧也保留原文**，写回时原样序列化。
- 字段读取：`fields.dart` 的 `FieldBinding.read(tag, field)` 把帧值归一化为字符串（多值先按 `" / "` 连接显示）。
- 字段写入：只对"界面上真正改动过的字段"调用 `write`；空串 = 删除对应帧。多值字段写回时按 `" / "` 拆分为多值（仅对艺术家/作曲家/流派生效；其余字段整体单值）。
- 主标签策略（每容器一个主标签，默认只写主标签，其它实例只读并保留原文）：

| 容器 | 主标签 | 次要标签（只读保留；可选同步） |
|---|---|---|
| .mp3 | ID3v2（已有 v2.4 则保持 v2.4，否则新建/转换 v2.3） | ID3v1（可选"兼容同步"）、尾部 APEv2（只读） |
| .mp4/.m4a | MP4 ilst | – |
| .flac | Vorbis Comment + PICTURE | 文件头的 ID3v2（非标准，只读保留） |
| .ape | APEv2 | 尾部 ID3v1（保留原文） |
| .wav | `ID3 ` chunk（ID3v2，完整 Unicode） | LIST/INFO（读时兜底；写时对可编码字段做镜像） |

---

## 6. 字段 ↔ 帧 映射表

| 字段 (`TagField`) | ID3v2 | Vorbis Comment | MP4 ilst | APEv2 | RIFF INFO |
|---|---|---|---|---|---|
| title | TIT2 | TITLE | ©nam | Title | INAM |
| artist | TPE1 | ARTIST | ©ART | Artist | IART |
| album | TALB | ALBUM | ©alb | Album | IPRD |
| date | TYER(v2.3) / TDRC(v2.4) | DATE | ©day | Year | ICRD |
| track | TRCK `"n[/t]"` | TRACKNUMBER [+ TRACKTOTAL] | `trkn` 二进制 | Track | ITRK（读兼容 IPRT） |
| genre | TCON | GENRE | ©gen（读兼容 `gnre` 数字） | Genre | IGNR |
| comment | COMM（空描述那条） | COMMENT（读兼容 DESCRIPTION） | ©cmt | Comment | ICMT |
| albumArtist | TPE2 | ALBUMARTIST | aART | Album Artist（读兼容 AlbumArtist/ALBUMARTIST） | – |
| composer | TCOM | COMPOSER | ©wrt | Composer | – |
| disc | TPOS `"n[/t]"` | DISCNUMBER [+ DISCTOTAL] | `disk` 二进制 | Disc | – |
| compilation | TCMP `"1"` | COMPILATION `"1"` | `cpil`（1字节 0/1） | Compilation `"1"` | – |
| cover | APIC（type 3） | PICTURE 块（type 3） | `covr` | Cover Art (Front) 二进制项 | 存 ID3 chunk |

复合值约定：
- 音轨/光盘统一为 `(int number, int? total)`：Vorbis 写 `TRACKNUMBER=3` + `TRACKTOTAL=12`（读时兼容 `"3/12"` 合写、`TOTALTRACKS` 别名）；MP4 `trkn` 为 8 字节 `0000 | track(2) | total(2) | 0000`，`disk` 为 6 字节 `0000 | disc(2) | total(2)`；ID3 `TRCK="3/12"`。
- 年份：ID3v2.3 写 `TYER`（4 位）；v2.4 写 `TDRC`（ISO 日期字符串，接受 `2024`/`2024-05-01`）；其余格式就是文本。
- 流派：ID3 读时把 `"(17)"`、`"(17)Rock"` 还原为流派名；写时写文本（不写数字引用）；MP4 读 `gnre` 数字（=ID3v1 序号+1）转名字。
- 合辑：布尔，"1" 表示是；清空为删帧。

---

## 7. 各容器编解码器（核心工作）

### 7.1 MP3 —— ID3v2 (+ ID3v1)

**结构**：`ID3` 头 10 字节（版本 major/minor、flags、4 字节 syncsafe 总长）→ 可选扩展头 → 帧序列 → padding（全 0）→ [可选 v2.4 footer 10 字节] → MPEG 音频帧（不解析）。

**读**
- v2.4 帧头：`ID(4) + size(4, syncsafe) + flags(2)`；v2.3：`ID(4) + size(4, 普通大端) + flags(2)`；v2.2：`ID(3) + size(3)`，用映射表升格为 v2.3 ID（TT2→TIT2、TP1→TPE1、TAL→TALB、TYE→TYER、TRK→TRCK、TCO→TCON、COM→COMM、TP2→TPE2、TCM→TCOM、TPA→TPOS、PIC→APIC）。
- 帧标志：v2.4 压缩(0x08)→`ZLibCodec().decode`，加密(0x04)帧原样保留不解析，unsync(0x02) 反转义，数据长度指示(0x01) 先剥 4 字节；v2.3 压缩(0x80)/加密(0x40) 同理处理。
- 文本帧：首字节编码 `0=Latin-1, 1=UTF-16+BOM, 2=UTF-16BE, 3=UTF-8(v2.4)`；去除结尾 0 与多余 BOM；v2.4 文本内 `\x00` 分隔即多值，v2.3 不拆（`AC/DC` 不能当多值）。
- `COMM`：编码(1)+语言(3)+描述+空字节+正文；只把"描述为空"的 COMM 映射为注释字段，其余 COMM 当未知帧保留。
- `APIC`：编码(1)+MIME(latin1, 0 结尾)+图片类型(1)+描述+空字节+数据；v2.2 的 `PIC` 图片格式是 3 字节 `JPG`/`PNG`，升格时转成 MIME。
- padding 判定：帧头不是合法 ID（大写字母/数字或 4 个 0）即停。
- 音频起点 = `10 + size (+10 若有 footer)`；**写回时只用到这个数**，音频本身不解析。

**写（重建整个标签）**
- 帧序列化保持原版本（v2.2 升格为 v2.3 写）；v2.3 文本编码策略：纯 ASCII→Latin-1(0)，否则 UTF-16+BOM(1)；v2.4 允许 UTF-8(3)。
- 逐帧：`ID + size + flags(0) + payload`，**注意 v2.3 的 size 是普通大端、v2.4 是 syncsafe**（最常见的互操作事故点）；
- 头部总长 = 所有帧 + padding（默认 2048 字节；选项可设 0 或复用旧 padding 长度），syncsafe 编码，上限 256MB。
- 文件重写：`新 ID3v2 字节 + 原文件[旧音频起点, EOF) 流拷贝`；若旧标签为 v2.4 且带 footer，重新生成时不写 footer。
- `ID3v1`（可选兼容同步）：末尾 128 字节 `"TAG"` + 30/30/30/4/30/1 固定字段（v1.1 第 125 字节为音轨号且注释只剩 28 字节）+ 流派序号。Latin-1 编码，**含非 Latin-1 字符的字段跳过并告警**，默认不同步（设置项"兼容 ID3v1"开启后，仅当全部字段可编码时才写）。

### 7.2 FLAC

**结构**：`"fLaC"` + 一串元数据块（1 字节 `last<<7 | type` + 3 字节大端长度）+ 音频帧。块类型：0 STREAMINFO（必为首块、34 字节，**原样不动**）、1 PADDING、2 APPLICATION、3 SEEKTABLE、4 VORBIS_COMMENT、5 CUESHEET、6 PICTURE。

**读**：顺序读块头，只对上表的 4/6 内容解码，其余块记录原始字节；4 号块：`vendor(4LE+str)` + `count(4LE)` + 若干 `len(4LE)+"KEY=value"(UTF-8)`；键大小写不敏感，支持重复键（多值）；6 号块：类型(4BE)、MIME(4BE+ASCII)、描述(4BE+UTF-8)、宽/高/色深/索引色(4BE×4)、数据(4BE+bytes)。兼容：若 Vorbis 注释里出现 `METADATA_BLOCK_PICTURE`（base64 的 PICTURE 块，Ogg 风格），用 `base64Decode` 解码识别，写回时改用原生 PICTURE 块并删除该注释项避免重复。若文件最前面有非标准 ID3v2，跳过它定位 `"fLaC"`，原样保留不解析。
音频起点 = 最后一个元数据块之后。

**写**：重建元数据块序列：STREAMINFO 不动 → 其他不认识/不修改的块原样 → 新 VORBIS_COMMENT（保留原 vendor 字符串）→ 新 PICTURE 块。padding 策略：尽量复用原 padding，使元数据区总长不变；放不下则整体加 8 KiB padding 块。重算 `last` 位与 24 位块长，写 `"fLaC" + blocks + 原音频[audio_offset..]`。STREAMINFO 里的音频 MD5 只覆盖音频帧，元数据改动不影响它。

### 7.3 MP4 / M4A（ISO BMFF）

**结构**：顶层 box 序列 `size(4BE) + type(4) [+ largesize 8]`（size==1 时用 64 位；size==0 到 EOF），典型顺序 `ftyp, moov, mdat` 或 `ftyp, mdat, moov`。标签路径 `moov/udta/meta/ilst`；`meta` 是 fullbox，头部后多 4 字节 version/flags（做嗅探：其后 4 字节若像 `hdlr`/`ilst` 的 box 头则不是 fullbox）。`ilst` 每个子 atom 是 `©nam`、`©ART`、`aART`、`trkn`、`disk`、`cpil`、`covr`、`©day`、`©gen`、`gnre`、`©wrt`、`©cmt`、`----`(freeform) 等，内部是 `data` atom：`type(4，高 3 字节 0，低字节为类型) + locale(4) + payload`；类型 `1=UTF-8, 0=二进制, 13=JPEG, 14=PNG, 21=有符号整数, 22=无符号整数`。`©` 即字节 `0xA9`。

**读**：用 `RandomAccessFile` 只扫顶层 box 头（seek 跳过 mdat，不读内容）；把整个 `moov` 读入内存（含封面通常几百 KB），解析到 `udta/meta/ilst`，把每个 item 解析成 `TagFrame`（`meta.type` 记类型、`BinaryValue` 存 trkn/disk/cpil/covr）；未知 atom 原样保存。

**写（关键：chunk 偏移修补）**
1. 重新扫顶层 box，若存在 `moof`（分片）或加密样本描述（`encv`/`enca`/`sinf`）→ 拒绝写。
2. 读 `moov`，应用字段/封面修改，自底向上重算 `ilst/meta/udta/moov` 尺寸并序列化出 `newMoov`。
3. `Δ = newMoov.length - oldMoov.length`。遍历所有 `trak/mdia/minf/stbl/stco`（每条目 4 字节 BE）和 `co64`（8 字节 BE）：**偏移 ≥ 旧 moov 末尾的条目 `+= Δ`**（moov 在 mdat 之前时 mdat 整体平移；moov 在文件尾时 Δ 不作用于任何条目）。`stco` 条修补后若溢出 32 位或为负 → 直接报错（或升级为 `co64`，列为后续增强）。
4. 写临时文件：按原顶层 box 顺序流式拷贝，遇到 `moov` 替换成 `newMoov`（尺寸用原 32 位头，超 4GB 才用 largesize），其它 box 原样流拷贝。
5. 若原文件无 `udta`/`meta`/`ilst`：补建（`meta` 内含最小 33 字节 `hdlr`：handler `mdir`，manufacturer `appl`）。

`moov` 里其它绝对偏移只有分片/加密场景才存在，已被第 1 步挡住，所以只需修 chunk offset 表。

### 7.4 APE（Monkey's Audio）+ APEv2

**结构**：文件头 `"MAC "` + 音频。APEv2 标签位于文件尾（罕见：文件头），由 header(32B，可选) + items + footer(32B) 组成：
`"APETAGEX"` + version(4LE: 2000/1000) + **tag_size(4LE：items+footer，不含 header)** + item_count(4LE) + flags(4LE：bit31 含 header、bit30 无 footer、bit29 本块是 header) + 8 字节 0。
item：`len(4LE) + flags(4LE：低 3 位类型 0=UTF-8 文本、1=二进制、2=外部定位；bit29 只读，需保留) + key(ASCII, 0x00 结尾) + value`。
v1.0(1000) 的 item 是 `key\0value\0` 对。标准键：`Title, Artist, Album, Year, Track, Genre, Comment, Album Artist, Composer, Disc, Compilation`；封面是二进制项 `Cover Art (Front)`，值为 `"文件名\0" + 图片字节`。

**读**：从 EOF 往前：先识别尾部 128 字节 ID3v1（`"TAG"`）或 Lyrics3（保留不动）；再在正确位置找 APE footer，用 tag_size/header 标志算标签起点，解析 items；v2 优先，键名大小写不敏感并接受别名（`AlbumArtist/ALBUMARTIST`、`Date`）。

**写**：`新文件 = 原文件[0, 旧APE起点) + 新 APEv2（header+items+footer，flags 置 bit31，header 置 bit29）+ 尾部原样保留的 ID3v1/Lyrics3 字节`；音频流式拷贝。APE 标签无 padding 概念，每次整体重建，条目的只读标志与未知键原样保留。

### 7.5 WAV（RIFF）

**结构**：`"RIFF" + size(4LE) + "WAVE"` + chunk 序列：`fourcc(4) + size(4LE) + payload + (size 为奇数补 1 字节 0)`。相关 chunk：`fmt `、`data`（音频，不动）、`LIST`（类型 `INFO`：子块 `INAM/IART/IPRD/ICRD/ITRK/IGNR/ICMT/ISFT…`）、`ID3 `（内含完整 ID3v2 标签，foobar2000/TagLib 惯例；也有小写 `id3 `，读时大小写不敏感匹配，写时用 `ID3 `）。

**读**：顺序走 chunk 头（seek 跳过 payload）；解析 `ID3 ` chunk 复用 `id3v2.dart` 的**只读解析器**（拆出 `readTagBytes(Uint8List)` 与写分离）；解析 `LIST/INFO` 子块：值按 UTF-8 尝试、失败回退 CP1252 解码（历史 ANSI 代码页，含中文 GBK 的罕见情形记录 warning 并保留原字节）。字段合并：ID3 优先，INFO 补缺。

**写**：主写 `ID3 ` chunk（创建或替换，payload 为 ID3v2 字节流）；`INFO` 做兼容镜像：对能编码成 CP1252 的字段更新/新增对应子块，不能编码的留空不写。按原 chunk 顺序重建：替换的 chunk 原位写，新增的追加在文件尾（`data` 位置不变，音频只是被原样拷贝）；重算 RIFF size（= 文件长 − 8）；>4GB 拒绝。`fmt `、`data` 及未知 chunk 原样流拷贝。

### 7.6 扩展名与魔数路由

| 扩展名 | 首选 codec | 魔数复核 |
|---|---|---|
| .mp3 | mp3 | 头 `ID3` 或首帧 `0xFFEx` |
| .mp4/.m4a | mp4 | 首个 box 为 `ftyp` |
| .flac | flac | `fLaC`（或 `ID3` 后跟 `fLaC`） |
| .ape | ape | `MAC ` |
| .wav | wav | `RIFF….WAVE` |
| .aac | aacAdts（仅文件头 ID3v2 读写，尽力而为） | `0xFFF` / `ID3` |

扩展名与魔数冲突时按魔数、并在 `warnings` 记录；识别不了的文件在列表中标灰、不支持保存。

---

## 8. 封面

- 统一对象 `CoverArt{data, mime, pictureType, description}`；`covers.dart` 用魔数判 JPEG(`FF D8 FF`)/PNG(`89 50 4E 47 0D 0A 1A 0A`)，尺寸解析 PNG IHDR 与 JPEG SOFn 扫描（仅展示用，失败不影响读写）。上限：>8MiB 警告，>32MiB 拒绝。
- 存储映射见 §6；ID3v2 固定写 `pictureType=3`（Front Cover）、空描述；FLAC PICTURE 同；MP4 写单个 `data`（13/14）；APEv2 文件名前缀按 MIME 取 `cover.jpg`/`cover.png`；WAV 走 ID3 chunk。
- 读取时取"主标签中类型 3 的第一张"，多张附图原样保留。
- Flutter 预览：`Image.memory(cover.data, errorBuilder: …)` 原生支持 JPEG/PNG；没有封面时显示占位图标；底部面板显示 尺寸/大小/MIME + "导入…/删除"按钮（导入用文件选择通道选图片文件，macOS/Windows 走原生对话框；Android 走 `ACTION_OPEN_DOCUMENT`）。

---

## 9. 写回事务与安全

```dart
Future<void> atomicRewrite(String path, void Function(RandomAccessFile out) build) async {
  final dir = p.dirname(path);                  // 自行用字符串处理，不引 path 包
  final tmp = File('$dir/.${p.basename(path)}.tagtmp.$pid.$rand');
  final out = await tmp.open(mode: FileMode.write);
  try {
    build(out);                                 // codec 写：标签 + 流拷贝音频（1MiB 缓冲）
    await out.flush(); await out.close();
    await replaceFile(tmp.path, path);          // 见下
  } catch (_) { await out.close().catchError((_){}); await tmp.delete().catchError((_){}); rethrow; }
}
```

- **原子替换**：POSIX（macOS）`rename` 原子覆盖。Windows 上 Dart 的 `File.rename` 覆盖已存在目标不保证成功 → `replaceFile` 先尝试 `rename`，失败走 `原文件→.bak、tmp→原文件、删 .bak` 三步，任一步失败则回滚；可选保留 `.bak`（设置项，默认关，仅在本次会话首次写该文件时生成）。
- **不变量**：音频字节逐字节不变（流拷贝的源区间由"旧文件重新定位"得到，不依赖缓存）；未知帧/块/box 原样透传；只要解析出任何"尺寸越界/自相矛盾"就抛 `CorruptFile`，不写半成品。
- **回读校验**：写完后重新 `codec.read` 一次，比对我们刚写入的字段值是否一致；不一致则报告失败（原文件已被替换的情况会把 `.bak` 恢复回去——若开启备份）。
- **权限与属性**：桌面替换后 `chmod` 拷贝原权限位（`FileStat.mode`）；Android 写回走 `ContentResolver.openOutputStream(uri, "w")` 截断写入。
- 单写者：同一时刻只有一个写任务（写 isolate 串行处理选中文件队列），UI 显示进度条与结果汇总。

---

## 10. Flutter UI 设计（对照 kid3 参考图还原）

```
宽屏 (≥ 720dp: macOS/Windows/平板)
┌─────────────────────────┬─────────────────────────────────────────────────────┐
│(红绿灯) 浅灰边栏 #EEEEEE │ 白底工具条: [保存] [添加文件夹] [添加文件和文件夹]      │
│ 标题: [___________ ⌄]   ├─────────────────────────────────────────────────────┤
│ 艺术家: [_________ ⌄]   │ 文件名    ▲ │ 路径 │ 标签 │ 标题 │ 音轨 │ 艺术家        │
│ 专辑: [___________ ⌄]   │ ♪ 01-夜曲.mp3  demo_music  ID3v2.3  夜曲  1/12  周杰伦 │
│ 年份:[__⌄] 音轨:[_⌄] 流派 │ ♪ 02-发如雪.flac demo_music Vorbis 发如雪 2/12 周杰伦 │
│ 注释: [___________ ⌄]   │ （白底 / #F5F5F5 交替行；选中行系统强调蓝 #0A64E8 白字）  │
│ 专辑艺术家 / 作曲家 / 光盘编号+□合辑 │                                          │
│ ─────────────────────── │                                                     │
│ 封面区：正方形 1:1，宽=边栏宽，底色 #F5F5F5，中央光盘占位图标                   │
└─────────────────────────┴─────────────────────────────────────────────────────┘
窄屏 (Android 手机): 顶栏（mp3tag + 三个图标按钮）+ 紧凑列表（文件名/标题/艺术家）；
                    点文件 push 出 TagDetailPage（表单 + 方形封面 + 状态栏）。
```

- **无标题栏（macOS）**：`MainFlutterWindow` 设置 `fullSizeContentView` + `titlebarAppearsTransparent` +
  `titleVisibility = .hidden` + `titlebarSeparatorStyle = .none`，只保留红绿灯；边栏顶部留 38pt 并在
  空白区用 `onPanStart` → `mp3tag/window` `drag` → `NSWindow.performDrag(with:)` 拖动窗口。
- **配色（`ui/palette.dart`，对照参考图取色）**：边栏 `#EEEEEE`、封面区 `#F5F5F5`、光盘 `#E1E1E1`、
  分隔线 `#D6D6D6`、表头底边 `#E3E3E3`、交替行 `#F5F5F5`、输入框 `#FDFDFD`/描边 `#D6D6D6`、
  主文字 `#1D1D1F`、次级 `#6E6E73`、强调蓝 `#0A64E8`；右侧内容区纯白。
- **左侧表单（TagForm）**：标签在上（13px 半粗 `标题:` 形式）、白底圆角输入框在下（右侧下拉箭头图标）；
  年份/音轨/流派一行，光盘编号 + 合辑一行；注释单行。未选中文件时仍显示空表单（readOnly）；
  读取失败在表单顶部显示红色原因；改动过的字段以蓝色边框提示。控件为 `TextField` + `Checkbox`。
- **封面区（CoverPanel）**：`AspectRatio(1)` 正方形、铺满边栏宽度；无封面时底色 `#F5F5F5` + 自绘光盘
  占位图标（圆盘 + 右上扇形缺口与同心弧）；有封面时铺满显示；选中文件后右上角出现导入/删除小按钮。
- **右侧工具条（EditorToolbar）**：三个胶囊按钮——**保存**（仅在有选中且有未保存修改时可用，
  把改动保存到当前文件；多选时应用到全部选中）、**添加文件夹**（选一个目录扫描后追加到列表）、
  **添加文件和文件夹**（一次多选文件/文件夹，混合追加）。busy 时按钮旁显示小菊花。
  快捷键：Cmd/Ctrl+S 保存、Cmd/Ctrl+O 添加文件夹；`MP3TAG_OPEN_DIR=<目录>` 启动时自动打开。
- **文件列表（FileTable）**：仿系统文件浏览器，按平台切换样式：
  - macOS：Finder 列表——白底、`#F5F5F5` 交替行、系统强调蓝选中、表头白底 + 细分隔线 + 文件名排序箭头；
  - Windows：资源管理器「详细信息」——浅蓝选中 + 细边框、悬停高亮；
  - Android：Material 选中高亮、行高更大。
  - 列（对照参考图）：文件名、路径（`根目录名/子目录` 或松散文件所在目录，家目录缩写 `~`）、标签、
    标题、音轨、艺术家；标签/音轨固定宽，其余按比例分配；宽度不够时依次隐藏路径/标签/音轨。
  - 摘要数据：`scanDirectoryWithTags` / `scanPathsWithTags` 一次读出 tagLabel/title/track/artist/size；
    损坏文件标红并带错误 Tooltip；保存成功后用 `WriteReport.summary` 即时更新对应行。
  - 单击选中，Cmd/Ctrl 单击追加/取消多选。
- **状态（TagEditorState）**：`files`、`_selected`、`formValues`、`dirtyFields`、`coverChanged`、`busy`。
  选中后 `Isolate.run` 读取；并发用 `_loadToken` 丢弃过期结果，值写入后再递增 `formGeneration`
  让表单控制器同步。`loadFolder` 替换列表（启动目录/测试）；`addFolder`/`addItems` 通过
  `_mergeEntries` 按 id 去重追加。
- **批处理**：多选后改字段 → 保存写入全部选中；`autoNumberTracks()` 状态层保留（界面不再提供按钮）。

**平台通道（不引插件）**

| 通道 | macOS (Swift, Runner) | Windows (C++ runner) | Android (Kotlin, MainActivity) |
|---|---|---|---|
| `mp3tag/folder` `pickFolder()` | `NSOpenPanel(canChooseDirectories=true)` | `IFileOpenDialog(FOS_PICKFOLDERS)` | `ACTION_OPEN_DOCUMENT_TREE` + `takePersistableUriPermission` |
| `mp3tag/folder` `pickItems()` | `NSOpenPanel` 多选文件+文件夹 → `[路径]` | `IFileOpenDialog(FOS_ALLOWMULTISELECT)` 多选文件（Windows 对话框不能同时选文件夹） | – |
| `mp3tag/storage` `pickDocuments()` | – | – | `ACTION_OPEN_DOCUMENT` 多选 `audio/*` → `[{uri,name,size}]` |
| `mp3tag/window` `drag()` | `NSWindow.performDrag(with:)` | – | – |
| `mp3tag/folder` `pickFile(mime)` | `NSOpenPanel` 选单文件（封面导入） | `IFileOpenDialog` | `ACTION_OPEN_DOCUMENT` |
| `mp3tag/storage` `scanTree(uri)` | – | – | `DocumentsContract` 递归列举 → `[{uri,name,relPath,size}]` |
| `mp3tag/storage` `copyToCache(uri)` | – | – | `ContentResolver.openInputStream` 拷到 `cacheDir/edit/<id>/<name>`，返回本地路径 |
| `mp3tag/storage` `writeBack(uri, localPath)` | – | – | `openOutputStream(uri,"w")` 流式写回，结束后删缓存副本 |

桌面 `FileSystemStore`：`scan` = `dart:io` 直接扫；`materialize/commit` 空操作。Android `SafStore`：引擎处理的永远是缓存副本的普通路径（因此 `dart:io` + `Isolate.run` 全程可用）；写回后源 URI 即更新。备选兜底（若想让 Android 也直接按路径读写）：申请"所有文件访问"`MANAGE_EXTERNAL_STORAGE`，存储层退化为桌面实现，但受应用商店政策限制，仅作 M5 之前的临时方案。macOS 沙箱 App 需在 entitlements 加 `com.apple.security.files.user-selected.read-write`；Android `AndroidManifest.xml` 不需要存储权限（SAF 授权即可）。

---

## 11. 并发与性能

- 只读元数据区：ID3v2 读头+标签；FLAC 读元数据块；MP4 只 seek 顶层 box 头、只把 `moov` 读进内存；APEv2 从尾读 footer；WAV seek 走 chunk 头 → 解析成本 O(元数据)，与音频时长无关。
- 写回时大区间一律 1MiB 缓冲 `readSync/writeFrom` 流式拷贝；封面等中块（≤32MiB）允许整块进内存。
- `Isolate.run` 传路径字符串、返回模型/报告（小对象）；封面字节若需要跨 isolate 可换 `TransferableTypedData`，先不做。
- 扫描 1 万文件只做 `Directory.list`，不读内容；列表用 `ListView.builder` 懒构建。

---

## 12. 错误处理

```dart
sealed class TagException implements Exception { final String path, message; }
class CorruptFile      extends TagException {}   // 尺寸越界、结构矛盾、不可解析
class UnsupportedFile  extends TagException {}   // 不认识的容器/加密/分片
class ReadOnlyFile     extends TagException {}   // 权限不足、SAF 无写授权
class WriteFailed      extends TagException {}   // 写临时文件/替换/回读校验失败
```

- 读取失败：文件在列表标红/标灰，选中时表单显示错误原因；不影响其它文件。
- 批量写入失败不中断队列，最后汇总弹窗列出每个失败文件与原因；写失败时原文件保持不变（临时文件已清理/回滚）。
- 解析器全部做边界检查（任何长度字段先与剩余字节数比较），坏文件只抛异常不崩溃；`warnings` 收集"可继续但需知晓"的情况（扩展名与魔数不符、INFO 编码异常、跳过不可编码的 ID3v1 字段等）。

---

## 13. 测试策略

- **单元测试（core，纯 Dart）**：夹具用 Dart 常量（hex/base64）在测试内构造或由 `tool/make_fixtures.dart` 生成二进制：
  ID3v2.2/2.3/2.4 各种编码与帧标志、syncsafe 边界、padding；MP4 moov 前置/后置/带 free、trkn/disk/cpil/covr、co64；FLAC padding 复用/扩容、legacy base64 封面；APEv2 header/footer 标志、v1.0、只读项、尾部 ID3v1；RIFF 奇数长度 pad、ID3 大小写、INFO 编码回退。
- **往返性质**：随机字段值 → 写 → 读回相等；**音频区字节哈希前后相等**；写两次幂等；未知帧保留。
- **鲁棒性**：截断/垃圾字节样本，断言抛 `CorruptFile` 且不产生半成品（目录里无残留临时文件）。
- **Widget 测试（flutter_test）**：脏字段状态机、切换选中提示、批量应用调用（用假 `TagService`）。
- **开发期对照**（不进运行时）：`tool/crosscheck.py` 调 ffprobe/mutagen/kid3-cli 读我们写的文件核对；真实样本用 ffmpeg 生成。发布前在 macOS Music、foobar2000、Windows 资源管理器音乐属性里抽查读回。

---

## 14. 里程碑与规模估算

| 阶段 | 内容 | 预估新增行数 |
|---|---|---|
| M0 | `flutter create --platforms=macos,windows,android`；目录骨架；空 UI（表单/列表/封面占位/状态栏）；`TagEditorState` 骨架 | ~350 |
| M1 | `binio`、`model`、`fields`；`id3v2` 读（含 v2.2 升格）、`id3v1` 读；`dart:io` 扫描；列表+表单+选中联动（只读） | ~950 |
| M2 | 原子写管线；`id3v2` 写（v2.3/v2.4、padding、帧标志）；"应用修改"+ 错误汇总 + 脏状态机 | ~650 |
| M3 | FLAC ~300、MP4 ~450、APEv2 ~280、WAV ~300（读写与偏移修补） | ~1330 |
| M4 | 封面：core `covers` + 各格式存取 + `CoverPanel` 预览/导入/删除 | ~300 |
| M5 | 平台通道：macOS NSOpenPanel、Windows IFileOpenDialog、Android SAF `SafStore` | ~400（Swift/Kotlin/C++ + Dart 封装） |
| M6 | 批处理（自动编号/批量设值）、快捷键、状态栏、总结对话框；`tool/` 脚本 | ~400 |
| – | 测试（贯穿各阶段） | ~1000+ |

引擎（core）约 2800–3200 行 Dart，Flutter UI 约 900–1100 行，原生桥约 300–400 行。纯 Dart 部分零第三方依赖。

---

## 15. 风险与取舍

- **Android SAF 拷贝成本**：编辑前把文件拷进缓存（GB 级 WAV 会慢）→ 可接受；桌面端无此开销。先用 `MANAGE_EXTERNAL_STORAGE` 直路径作为过渡手段，SAF 完成后再切换。
- **Windows 原子替换语义**：`File.rename` 覆盖行为不保证，必须走 `replaceFile` 兜底并测试。
- **ID3v2 互操作**：默认写 v2.3（播放器兼容面最广），v2.4 保持原版本；v2.3/v2.4 帧长字节序差异是头号事故点，用专门单测钉住。
- **多值简化**：UI 单行 + `" / "` 约定，编辑后原多值帧会合并为按分隔符拆分的形式；未改动字段的多值不受影响。
- **不支持的复杂情况显式拒绝**：分片 MP4、加密文件、RF64/超 4GB WAV、超大封面 —— 报错信息说明原因，不做静默降级。
- **无 Web**：`dart:io`（ZLibCodec、RandomAccessFile）是引擎的基础，去掉 Web 后不需要存储抽象的第二套实现。

---

## 16. 实现说明（落地时的补充与偏差）

- **文件布局**：`lib/core/` 为纯 Dart 引擎（不 import flutter）；容器层拆出 `formats/mp3.dart`（`Mp3Codec` / `AacCodec`），
  ID3 编解码在 `id3v2.dart` / `id3v1.dart`。`tag_service.dart` 负责容器探测（魔数优先于扩展名）、`apply` 事务与回读校验、目录扫描。
- **标签存在性**：`TagInstance.meta['present']` 标记主标签是否物理存在。`readFieldFromFile` 的兜底规则：
  主标签存在（或已有内容）时只看主标签；主标签整体缺失才回退到次要标签（WAV→INFO、MP3/APE→ID3v1）。
  这样"清空字段"不会从旧 ID3v1 里把值读回来。
- **ID3v2.3 整标签 unsynchronisation**：按帧反转义（帧边界仍按存储尺寸切分），避免整块反转义后帧长错位。
- **v2.2、压缩帧、加密帧**：v2.2 读入时升格为 v2.3 帧（无法映射的帧丢弃并计入 warnings）；zlib 压缩帧用 `dart:io` 的 `ZLibCodec` 解压；
  加密帧原样透传（保留原始 flags）。
- **WAV**：旧 `ID3 ` chunk 原位替换（无则追加）；INFO 重建时未改动的子块写回原始字节（不重新编码），
  未知子块（如 ISFT）保留；不能以 CP1252 表示的字段不参与镜像。
- **MP4**：ilst 中不可编辑的 atom（`©lyr`、`----` freeform、`tmpo` 等）以整项原始字节透传；空文件（无 udta/meta/ilst）
  自动补建含最小 `hdlr(mdir/appl)` 的 meta。
- **macOS**：Xcode 27 不再支持模板默认的 10.15 部署目标，`Runner.xcodeproj` 已改为 `MACOSX_DEPLOYMENT_TARGET = 12.0`。
- **平台通道**：`mp3tag/folder`（macOS `pickFolder`/`pickImage`；Windows `pickFolder`/`pickImage`）、
  `mp3tag/storage`（Android `pickFolder`/`pickImage`/`scanTree`/`copyToCache`/`writeBack`）。
- **列表摘要扫描**：`scanDirectoryWithTags(root)` 逐文件读取元数据生成 `FileSummary`（tagLabel/title/track/artist/size），
  损坏文件记为「损坏」并把异常信息带到行 Tooltip；`TagService.apply` 成功后返回写回后的摘要，状态层 `_applySummary` 用它即时更新行。
- **界面还原（第二轮）**：按用户提供的 kid3 截图重做配色与布局——macOS 无标题栏（`fullSizeContentView`）、
  浅灰边栏表单、底部与边栏等宽的方形封面占位（自绘光盘图标）、右侧白底三按钮工具条与
  文件名/路径/标签/标题/音轨/艺术家列；新增 `addFolder`/`addItems`（混合扫描 `scanPathsWithTags`，按 id 去重）。
- **Android 缓存副本生命周期（修复）**：`MainActivity.writeBack` 写回 SAF 文档后会删除本地缓存副本，旧 `SafStore.commit` 未重置
  `ready/localPath`，导致保存后 `_loadEntry` 复读已删除的缓存文件而报「文件不存在」、表单与列表清空（所有格式均受影响，
  桌面端 `FileSystemStore` 直接读写原文件不受影响）。现在 `commit` 成功后标记 `ready=false; localPath=''`，
  `materialize` 在缓存文件不存在时自动重新 `copyToCache`；`test/saf_store_test.dart` 用模拟 `mp3tag/storage` 通道的
  假 SAF（写回后删除缓存）覆盖该回归。
- **FLAC（修复）**：旧式写在 VORBIS_COMMENT 里的 base64 `METADATA_BLOCK_PICTURE` 封面，此前只改文字字段保存时会因
  `legacy` 标记在注释与 PICTURE 块两处都被跳过而丢失——现在写回时统一升格为原生 PICTURE 块；`FlacCodec.read` 补上
  `present` 标记，没有任何 VORBIS_COMMENT 块的 FLAC 列表摘要显示「无标签」而不是「Vorbis」。
- **逐格式迁移/兼容审计（第三轮）**：
  - 首次保存迁移：仅靠次要标签显示的容器（MP3 仅 ID3v1、MP3 仅尾部 APEv2 只读视图、APE 仅 ID3v1、
    WAV 仅 RIFF INFO）在首次写入新主标签前，先把次要标签里已有的字段复制进主标签再叠加本次改动，
    修复“只改一个字段，其余字段被主标签遮住而消失”的问题；MP3 尾部只有 APEv2 时列表标签显示 APEv2。
  - 封面兜底与删除：ID3v2 与 FLAC 的非前置类型图片（APIC type 0、PICTURE type 4 等）也作为兜底封面显示；
    删除封面时清空所有图片帧（ID3v2 / FLAC / APE），避免兜底封面“删不掉”。
  - 日期读取：ID3v2 同时含 TDRC 与 TYER 时优先 TDRC，不再拼接成 `2005 / 2005-06-01`。
  - 标签存在性：MP4 无 ilst、ADTS AAC 无 ID3v2 时摘要标签为「无标签」（此前误显示 MP4 / ID3v2.3）。
  - 兼容性：ID3v2.4 帧长未按 syncsafe 编码的旧文件（旧 iTunes）按普通大端兜底解析；MP4 文本 data 类型 2（UTF-16）可解码。
  - 实测（真实 afconvert 生成的 M4A / WAV / FLAC）编辑全部字段 + 封面后回读一致、`afinfo` 正常、M4A 内未知 `----` freeform 项保留。
- **平台风格对话框**：`dialogs.dart` 按 `uiPlatform()` 分支——macOS 仿 NSAlert（#ECECEC 圆角面板、自绘应用图标、系统蓝默认按钮、回车触发默认按钮）；
  Windows 仿系统消息框（白底正文 + #F0F0F0 按钮条、默认按钮 #0078D7 描边）；Android 保持 Material 3 `AlertDialog`。
  保存结果、未保存询问、封面导入失败提示均走同一套对话框（不再用 SnackBar）。
- **验证**：`fvm flutter analyze` 零告警；58 个测试（core 45、状态层 6、SAF 模拟 2、widget 5，含「widget 已挂载后再选中文件，表单应同步显示标签值」与平台风格对话框回归测试）全部通过；
  用 macOS `afconvert` 生成的真实 WAV/M4A/FLAC 写入标签后 `afinfo`/`afconvert` 解码正常（M4A 的 stco 偏移 4096→4348 已自动修补）。
- **构建验证**：`fvm flutter build macos --debug` 与 `fvm flutter build apk --debug` 均成功（macOS 应用启动烟测正常）；Windows 原生代码需在 Windows 机器上 `fvm flutter build windows` 验证（本机为 macOS，未编译）。
