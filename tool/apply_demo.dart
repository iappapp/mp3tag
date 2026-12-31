// 开发期冒烟工具：给指定文件写入一组演示标签并回读打印。
// 用法：fvm dart run tool/apply_demo.dart <file>...
import 'dart:io';

import 'package:mp3tag/core/fields.dart';
import 'package:mp3tag/core/tag_service.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: apply_demo <file>...');
    exit(64);
  }
  const svc = TagService();
  for (final path in args) {
    final r = await svc.apply(path, changes: const {
      TagField.title: 'Tone 标题',
      TagField.artist: 'mp3tag / Dart',
      TagField.album: 'Integration',
      TagField.date: '2026',
      TagField.track: '1/1',
      TagField.genre: 'Electronic',
      TagField.comment: 'written by pure Dart engine',
    });
    stdout.writeln('${r.ok ? 'OK ' : 'ERR'} $path ${r.error ?? ''}');
    if (r.ok) {
      final m = await svc.read(path);
      for (final f in const [
        TagField.title,
        TagField.artist,
        TagField.album,
        TagField.date,
        TagField.track,
        TagField.genre,
        TagField.comment,
      ]) {
        stdout.writeln('  ${f.name}: ${readFieldFromFile(m, f)}');
      }
      if (m.warnings.isNotEmpty) stdout.writeln('  warnings: ${m.warnings}');
    }
  }
}
