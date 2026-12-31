import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// 随机/顺序读取字节流的小工具，封装 ByteData 的大小端访问。
class ByteReader {
  final Uint8List bytes;
  final ByteData _bd;
  int offset;

  ByteReader(this.bytes, [this.offset = 0])
      : _bd = ByteData.sublistView(bytes);

  int get length => bytes.length;
  int get remaining => bytes.length - offset;
  bool get atEnd => offset >= bytes.length;

  void _need(int n) {
    if (offset + n > bytes.length || n < 0) {
      throw RangeError('需要 $n 字节，剩余 $remaining');
    }
  }

  int u8() {
    _need(1);
    return bytes[offset++];
  }

  int u16be() {
    _need(2);
    final v = _bd.getUint16(offset, Endian.big);
    offset += 2;
    return v;
  }

  int u16le() {
    _need(2);
    final v = _bd.getUint16(offset, Endian.little);
    offset += 2;
    return v;
  }

  int u24be() {
    _need(3);
    final v = (bytes[offset] << 16) | (bytes[offset + 1] << 8) | bytes[offset + 2];
    offset += 3;
    return v;
  }

  int u32be() {
    _need(4);
    final v = _bd.getUint32(offset, Endian.big);
    offset += 4;
    return v;
  }

  int u32le() {
    _need(4);
    final v = _bd.getUint32(offset, Endian.little);
    offset += 4;
    return v;
  }

  int u64be() {
    _need(8);
    final v = _bd.getUint64(offset, Endian.big);
    offset += 8;
    return v;
  }

  int u64le() {
    _need(8);
    final v = _bd.getUint64(offset, Endian.little);
    offset += 8;
    return v;
  }

  /// 零拷贝视图并前移游标。
  Uint8List view(int n) {
    _need(n);
    final v = Uint8List.sublistView(bytes, offset, offset + n);
    offset += n;
    return v;
  }

  /// 零拷贝视图，不改游标。
  Uint8List viewAt(int start, int n) {
    if (start < 0 || n < 0 || start + n > bytes.length) {
      throw RangeError('视图越界: $start+$n > ${bytes.length}');
    }
    return Uint8List.sublistView(bytes, start, start + n);
  }

  void skip(int n) {
    _need(n);
    offset += n;
  }

  void seek(int pos) {
    if (pos < 0 || pos > bytes.length) {
      throw RangeError('seek 越界: $pos > ${bytes.length}');
    }
    offset = pos;
  }

  int peekU32be(int at) => _bd.getUint32(at, Endian.big);
  int peekU32le(int at) => _bd.getUint32(at, Endian.little);
}

/// 顺序写字节流。
class ByteWriter {
  final BytesBuilder _b = BytesBuilder(copy: false);

  int get length => _b.length;

  void u8(int v) => _b.addByte(v & 0xFF);

  void u16be(int v) {
    _b.addByte((v >> 8) & 0xFF);
    _b.addByte(v & 0xFF);
  }

  void u16le(int v) {
    _b.addByte(v & 0xFF);
    _b.addByte((v >> 8) & 0xFF);
  }

  void u24be(int v) {
    _b.addByte((v >> 16) & 0xFF);
    _b.addByte((v >> 8) & 0xFF);
    _b.addByte(v & 0xFF);
  }

  void u32be(int v) {
    _b.addByte((v >> 24) & 0xFF);
    _b.addByte((v >> 16) & 0xFF);
    _b.addByte((v >> 8) & 0xFF);
    _b.addByte(v & 0xFF);
  }

  void u32le(int v) {
    _b.addByte(v & 0xFF);
    _b.addByte((v >> 8) & 0xFF);
    _b.addByte((v >> 16) & 0xFF);
    _b.addByte((v >> 24) & 0xFF);
  }

  void u64be(int v) {
    for (var s = 56; s >= 0; s -= 8) {
      _b.addByte((v >> s) & 0xFF);
    }
  }

  void u64le(int v) {
    for (var s = 0; s <= 56; s += 8) {
      _b.addByte((v >> s) & 0xFF);
    }
  }

  void bytes(List<int> data) => _b.add(data);

  void zeros(int n) {
    const chunk = 4096;
    final z = Uint8List(chunk);
    var left = n;
    while (left > 0) {
      final k = left < chunk ? left : chunk;
      _b.add(k == chunk ? z : Uint8List(k));
      left -= k;
    }
  }

  Uint8List toBytes() => _b.toBytes();
}

int decodeSyncsafe(Uint8List b, [int off = 0]) =>
    ((b[off] & 0x7F) << 21) |
    ((b[off + 1] & 0x7F) << 14) |
    ((b[off + 2] & 0x7F) << 7) |
    (b[off + 3] & 0x7F);

bool isValidSyncsafe(Uint8List b, int off) =>
    (b[off] | b[off + 1] | b[off + 2] | b[off + 3]) < 0x80;

void writeSyncsafe(ByteWriter w, int v) {
  w.u8((v >> 21) & 0x7F);
  w.u8((v >> 14) & 0x7F);
  w.u8((v >> 7) & 0x7F);
  w.u8(v & 0x7F);
}

// ---------------------------------------------------------------------------
// 路径辅助（不依赖 package:path）
// ---------------------------------------------------------------------------

String dirName(String path) {
  var i = path.lastIndexOf('/');
  final j = path.lastIndexOf('\\');
  if (j > i) i = j;
  if (i < 0) return '.';
  if (i == 0) return path.substring(0, 1);
  return path.substring(0, i);
}

String baseName(String path) {
  var i = path.lastIndexOf('/');
  final j = path.lastIndexOf('\\');
  if (j > i) i = j;
  return i < 0 ? path : path.substring(i + 1);
}

String joinPath(String dir, String name) {
  if (dir.endsWith('/') || dir.endsWith('\\')) return '$dir$name';
  return '$dir${Platform.pathSeparator}$name';
}

String extensionLower(String path) {
  final name = baseName(path);
  final i = name.lastIndexOf('.');
  return i <= 0 ? '' : name.substring(i).toLowerCase();
}

String stripExtension(String name) {
  final i = name.lastIndexOf('.');
  return i <= 0 ? name : name.substring(0, i);
}

/// 读出源文件 [offset, offset+count) 的字节。
Future<Uint8List> readExactAt(RandomAccessFile raf, int offset, int count) async {
  await raf.setPosition(offset);
  final data = await raf.read(count);
  if (data.length != count) {
    throw StateError('读取越界或文件被截断（offset=$offset count=$count got=${data.length}）');
  }
  return data;
}

// ---------------------------------------------------------------------------
// 原子写回
// ---------------------------------------------------------------------------

const int _copyChunk = 1 << 20;

/// 把 [src] 中 [start, start+length) 的字节流式拷贝到 [dst] 当前位置。
Future<void> copyRange(
    RandomAccessFile src, RandomAccessFile dst, int start, int length) async {
  if (length <= 0) return;
  await src.setPosition(start);
  var remaining = length;
  while (remaining > 0) {
    final n = remaining < _copyChunk ? remaining : _copyChunk;
    final data = await src.read(n);
    if (data.isEmpty) {
      throw StateError('读取源文件提前结束（期望还剩 $remaining 字节）');
    }
    await dst.writeFrom(data);
    remaining -= data.length;
  }
}

/// 用 [build] 写同目录临时文件，成功后原子替换 [path]；失败清理临时文件。
Future<void> atomicRewrite(
    String path, Future<void> Function(RandomAccessFile out) build) async {
  final dir = dirName(path);
  final base = baseName(path);
  final rand = Random().nextInt(0x7FFFFFFF).toRadixString(36);
  final tmpPath = joinPath(dir, '.$base.tagtmp.$pid.$rand');
  final tmp = File(tmpPath);
  RandomAccessFile? out;
  try {
    out = await tmp.open(mode: FileMode.write);
    await build(out);
    await out.flush();
    await out.close();
    out = null;
    await replaceFile(tmpPath, path);
  } catch (_) {
    if (out != null) {
      try {
        await out.close();
      } catch (_) {}
    }
    try {
      if (tmp.existsSync()) await tmp.delete();
    } catch (_) {}
    rethrow;
  }
}

/// 用 [tmpPath] 替换 [targetPath]。POSIX 上 rename 即原子覆盖；
/// Windows 上若覆盖失败，退化为 原文件→.bak、tmp→原文件、删 .bak，失败则回滚。
Future<void> replaceFile(String tmpPath, String targetPath) async {
  try {
    await File(tmpPath).rename(targetPath);
    return;
  } on FileSystemException {
    // 继续走兜底路径。
  }
  final bakPath = '$targetPath.tagbak';
  final target = File(targetPath);
  final bak = File(bakPath);
  if (bak.existsSync()) await bak.delete();
  await target.rename(bakPath);
  try {
    await File(tmpPath).rename(targetPath);
  } catch (_) {
    try {
      await bak.rename(targetPath);
    } catch (_) {}
    rethrow;
  }
  try {
    await bak.delete();
  } catch (_) {}
}
