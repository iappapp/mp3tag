/// 标签引擎统一异常。
sealed class TagException implements Exception {
  final String path;
  final String message;
  const TagException(this.path, this.message);

  @override
  String toString() => '$runtimeType($path): $message';
}

/// 文件结构损坏、尺寸越界或自相矛盾。
class CorruptFile extends TagException {
  const CorruptFile(super.path, super.message);
}

/// 不支持的容器/特性（分片 MP4、加密、RF64、超出寻址范围等）。
class UnsupportedFile extends TagException {
  const UnsupportedFile(super.path, super.message);
}

/// 权限不足、只读文件等。
class ReadOnlyFile extends TagException {
  const ReadOnlyFile(super.path, super.message);
}

/// 写临时文件 / 原子替换 / 回读校验失败。
class WriteFailed extends TagException {
  const WriteFailed(super.path, super.message);
}
