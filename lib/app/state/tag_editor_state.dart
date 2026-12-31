import 'dart:collection';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../../core/covers.dart';
import '../../core/errors.dart';
import '../../core/fields.dart';
import '../../core/model.dart';
import '../../core/tag_service.dart';
import '../platform/store.dart';

/// 可在表单中编辑的字段（封面单独走 [TagEditorState.setCover]）。
const List<TagField> kEditableFields = [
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
  TagField.compilation,
];

enum EntryStatus { unknown, ok, corrupt, edited, failed }

class FileEntry {
  final MediaEntry media;
  EntryStatus status = EntryStatus.unknown;
  String? errorMessage;
  FileEntry(this.media);
}

class ApplySummary {
  final int ok;
  final int failed;
  final List<String> errors;
  const ApplySummary({required this.ok, required this.failed, this.errors = const []});
  bool get allOk => failed == 0;
}

Future<MediaFile> _isolateRead(String path) => const TagService().read(path);

Future<WriteReport> _isolateApply(String path, Map<TagField, String> changes,
    bool applyCover, CoverArt? cover, WriteOptions options) {
  return const TagService().apply(
    path,
    changes: changes,
    applyCover: applyCover,
    cover: cover,
    options: options,
  );
}

class TagEditorState extends ChangeNotifier {
  TagEditorState({TagService? service, MediaStore? store})
      : _service = service ?? const TagService(),
        _store = store ?? createMediaStore();

  // ignore: unused_field
  final TagService _service;
  final MediaStore _store;

  String? rootPath;
  List<FileEntry> files = [];
  final LinkedHashSet<String> _selected = LinkedHashSet<String>();

  MediaFile? current;
  String? _currentId;
  Map<TagField, String> formValues = {};
  Map<TagField, String> _loadedValues = {};
  Set<TagField> dirtyFields = {};
  bool coverChanged = false;
  CoverArt? cover;
  String? loadError;

  bool busy = false;
  String statusMessage = '';
  WriteOptions options = const WriteOptions();

  int _formGeneration = 0;
  int _loadToken = 0;

  Set<String> get selectedIds => _selected;
  bool get hasSelection => _selected.isNotEmpty;
  bool get hasDirty => dirtyFields.isNotEmpty || coverChanged;
  int get dirtyCount => dirtyFields.length + (coverChanged ? 1 : 0);
  int get formGeneration => _formGeneration;

  List<FileEntry> get selectedEntries =>
      files.where((f) => _selected.contains(f.media.id)).toList();

  FileEntry? get firstSelectedEntry {
    for (final f in files) {
      if (_selected.contains(f.media.id)) return f;
    }
    return null;
  }

  // -------------------------------------------------------------------------
  // 打开 / 扫描
  // -------------------------------------------------------------------------

  /// 替换整个列表（启动时自动打开目录、测试用）。
  Future<void> loadFolder(String root) async {
    _setBusy(true, '正在扫描…');
    try {
      final entries = await _store.scan(root);
      rootPath = root;
      files = [];
      _selected.clear();
      _clearCurrent();
      _mergeEntries(entries);
      _setStatus('已扫描 ${files.length} 个文件');
    } catch (e) {
      _setStatus('扫描失败：$e');
    } finally {
      _setBusy(false);
    }
  }

  /// 添加文件夹：选一个目录，把其中的音频文件追加到列表（按 id 去重）。
  Future<void> addFolder() async {
    if (busy) return;
    String? root;
    try {
      root = await _store.pickRoot();
    } catch (e) {
      _setStatus('添加文件夹失败：$e');
      return;
    }
    if (root == null) return;
    _setBusy(true, '正在扫描…');
    try {
      final entries = await _store.scan(root);
      rootPath ??= root;
      final added = _mergeEntries(entries);
      _setStatus(added == 0 ? '没有新的音频文件' : '已添加 $added 个文件');
    } catch (e) {
      _setStatus('扫描失败：$e');
    } finally {
      _setBusy(false);
    }
  }

  /// 添加文件和文件夹：一次选择多个文件或文件夹，追加到列表（按 id 去重）。
  Future<void> addItems() async {
    if (busy) return;
    List<MediaEntry>? entries;
    try {
      entries = await _store.pickItems();
    } catch (e) {
      _setStatus('添加失败：$e');
      return;
    }
    if (entries == null) return;
    final added = _mergeEntries(entries);
    _setStatus(added == 0 ? '没有新的音频文件' : '已添加 $added 个文件');
  }

  /// 把新条目并入列表，返回真正新增的数量。
  int _mergeEntries(List<MediaEntry> incoming) {
    final existing = {for (final f in files) f.media.id};
    var added = 0;
    for (final m in incoming) {
      if (!existing.add(m.id)) continue;
      final fe = FileEntry(m);
      if (m.errorMessage.isNotEmpty) {
        fe.status = EntryStatus.corrupt;
        fe.errorMessage = m.errorMessage;
      } else if (m.tagLabel.isNotEmpty) {
        fe.status = EntryStatus.ok;
      }
      files.add(fe);
      added++;
    }
    return added;
  }

  // -------------------------------------------------------------------------
  // 排序（文件名列）
  // -------------------------------------------------------------------------

  bool sortByNameAscending = true;

  void toggleNameSort() {
    sortByNameAscending = !sortByNameAscending;
    files.sort((a, b) {
      final c = a.media.name.toLowerCase().compareTo(b.media.name.toLowerCase());
      return sortByNameAscending ? c : -c;
    });
    notifyListeners();
  }

  void _clearCurrent() {
    _currentId = null;
    current = null;
    _loadedValues = {};
    formValues = {};
    dirtyFields = {};
    cover = null;
    coverChanged = false;
    loadError = null;
    _formGeneration++;
  }

  // -------------------------------------------------------------------------
  // 选中与加载
  // -------------------------------------------------------------------------

  /// 单选某个文件（窄屏进入详情页时使用）。
  Future<void> selectOnly(String id) async {
    if (busy) return;
    _selected
      ..clear()
      ..add(id);
    final first = firstSelectedEntry;
    if (first == null) {
      _clearCurrent();
      notifyListeners();
      return;
    }
    if (first.media.id == _currentId) {
      notifyListeners();
      return;
    }
    await _loadEntry(first);
  }

  Future<void> toggleSelected(String id, bool select) async {
    if (busy) return;
    if (select) {
      _selected.add(id);
    } else {
      _selected.remove(id);
    }
    final first = firstSelectedEntry;
    if (first == null) {
      _clearCurrent();
      notifyListeners();
      return;
    }
    if (first.media.id == _currentId) {
      notifyListeners();
      return;
    }
    await _loadEntry(first);
  }

  Future<void> _loadEntry(FileEntry entry) async {
    final token = ++_loadToken;
    _setBusy(true, '正在读取标签…');
    try {
      await _store.materialize(entry.media);
      final path = entry.media.localPath;
      final model = await Isolate.run(() => _isolateRead(path));
      if (token != _loadToken) return;
      current = model;
      _currentId = entry.media.id;
      _loadedValues = {
        for (final f in kEditableFields) f: readFieldFromFile(model, f) ?? '',
      };
      formValues = Map.of(_loadedValues);
      dirtyFields = {};
      cover = readCoverFromFile(model);
      coverChanged = false;
      loadError = null;
      if (entry.status != EntryStatus.edited) entry.status = EntryStatus.ok;
      entry.errorMessage = null;
      final sum = summarizeModel(model);
      entry.media.tagLabel = sum.tagLabel;
      entry.media.title = sum.title;
      entry.media.track = sum.track;
      entry.media.artist = sum.artist;
      if (model.warnings.isNotEmpty) {
        statusMessage = model.warnings.join('；');
      } else {
        statusMessage = '${entry.media.name} · $currentSummary';
      }
      // 值真正写入后再递增代数：表单控制器据此同步新值。
      _formGeneration++;
    } on TagException catch (e) {
      if (token != _loadToken) return;
      _currentId = entry.media.id;
      current = null;
      formValues = {};
      _loadedValues = {};
      dirtyFields = {};
      cover = null;
      coverChanged = false;
      loadError = e.message;
      entry.status = EntryStatus.corrupt;
      entry.errorMessage = e.message;
      entry.media.tagLabel = '损坏';
      entry.media.title = '';
      entry.media.track = '';
      entry.media.artist = '';
      statusMessage = '${entry.media.name}：${e.message}';
      _formGeneration++;
    } catch (e) {
      if (token != _loadToken) return;
      _currentId = entry.media.id;
      current = null;
      formValues = {};
      _loadedValues = {};
      dirtyFields = {};
      cover = null;
      coverChanged = false;
      loadError = '$e';
      entry.status = EntryStatus.failed;
      entry.errorMessage = '$e';
      entry.media.tagLabel = '失败';
      entry.media.title = '';
      entry.media.track = '';
      entry.media.artist = '';
      statusMessage = '${entry.media.name}：$e';
      _formGeneration++;
    } finally {
      if (token == _loadToken) _setBusy(false);
    }
  }

  /// 当前文件的容器与标签概况（如 `MP3 · ID3v2 2.3`）。
  String get currentSummary {
    final m = current;
    if (m == null) return '';
    final kind = m.container.name.toUpperCase();
    final primary = m.tagOfKind(primaryKindFor(m.container));
    if (primary == null) return kind;
    final v = primary.version.isEmpty ? '' : ' ${primary.version}';
    final present = primary.meta['present'] == false;
    return present ? '$kind · 无标签' : '$kind · ${_tagKindLabel(primary.kind)}$v';
  }

  String _tagKindLabel(TagKind k) {
    switch (k) {
      case TagKind.id3v2:
        return 'ID3v2';
      case TagKind.id3v1:
        return 'ID3v1';
      case TagKind.vorbis:
        return 'Vorbis Comment';
      case TagKind.mp4Ilst:
        return 'MP4 ilst';
      case TagKind.apev2:
        return 'APEv2';
      case TagKind.riffInfo:
        return 'RIFF INFO';
    }
  }

  // -------------------------------------------------------------------------
  // 表单编辑
  // -------------------------------------------------------------------------

  void setField(TagField field, String value) {
    if (current == null || !kEditableFields.contains(field)) return;
    formValues[field] = value;
    if (value == (_loadedValues[field] ?? '')) {
      dirtyFields.remove(field);
    } else {
      dirtyFields.add(field);
    }
    notifyListeners();
  }

  void discardChanges() {
    formValues = Map.of(_loadedValues);
    dirtyFields = {};
    coverChanged = false;
    cover = current == null ? null : readCoverFromFile(current!);
    _formGeneration++;
    notifyListeners();
  }

  void setCover(CoverArt? c) {
    if (current == null) return;
    cover = c;
    coverChanged = true;
    notifyListeners();
  }

  /// 校验并设置新封面；返回错误信息，null 表示成功。
  String? importCoverBytes(Uint8List bytes) {
    final err = validateCoverBytes(bytes);
    if (err != null) return err;
    setCover(coverFromBytes(bytes));
    return null;
  }

  Future<Uint8List?> pickCoverBytes() async {
    try {
      return await _store.pickImageBytes();
    } catch (e) {
      _setStatus('选择图片失败：$e');
      return null;
    }
  }

  // -------------------------------------------------------------------------
  // 写回
  // -------------------------------------------------------------------------

  Future<ApplySummary> applyChanges() async {
    final entries = selectedEntries;
    if (entries.isEmpty || !hasDirty) {
      return const ApplySummary(ok: 0, failed: 0);
    }
    final changes = <TagField, String>{
      for (final f in dirtyFields) f: formValues[f] ?? '',
    };
    final applyCoverFlag = coverChanged;
    final coverToWrite = cover;
    final opts = options;

    _setBusy(true, '正在写入 ${entries.length} 个文件…');
    var okCount = 0;
    final errors = <String>[];
    try {
      for (final e in entries) {
        try {
          await _store.materialize(e.media);
          final path = e.media.localPath;
          final report = await Isolate.run(
              () => _isolateApply(path, changes, applyCoverFlag, coverToWrite, opts));
          if (report.ok) {
            await _store.commit(e.media);
            okCount++;
            e.status = EntryStatus.edited;
            e.errorMessage = null;
            _applySummary(e, report);
          } else {
            e.status = EntryStatus.failed;
            e.errorMessage = report.error;
            errors.add('${e.media.name}：${report.error}');
          }
        } catch (err) {
          e.status = EntryStatus.failed;
          e.errorMessage = '$err';
          errors.add('${e.media.name}：$err');
        }
      }
    } finally {
      _setBusy(false);
    }

    dirtyFields = {};
    coverChanged = false;
    final cur = firstSelectedEntry;
    if (cur != null) {
      await _loadEntry(cur);
    }
    _setStatus('应用完成：成功 $okCount 个，失败 ${errors.length} 个');
    return ApplySummary(ok: okCount, failed: errors.length, errors: errors);
  }

  Future<ApplySummary> autoNumberTracks() async {
    final entries = selectedEntries;
    if (entries.isEmpty) return const ApplySummary(ok: 0, failed: 0);
    _setBusy(true, '正在自动编号…');
    var okCount = 0;
    final errors = <String>[];
    var n = 1;
    try {
      for (final e in entries) {
        final track = '$n';
        n++;
        try {
          await _store.materialize(e.media);
          final path = e.media.localPath;
          final report = await Isolate.run(() =>
              _isolateApply(path, <TagField, String>{TagField.track: track}, false, null,
                  const WriteOptions()));
          if (report.ok) {
            await _store.commit(e.media);
            okCount++;
            e.status = EntryStatus.edited;
            e.errorMessage = null;
            _applySummary(e, report);
          } else {
            e.status = EntryStatus.failed;
            e.errorMessage = report.error;
            errors.add('${e.media.name}：${report.error}');
          }
        } catch (err) {
          e.status = EntryStatus.failed;
          e.errorMessage = '$err';
          errors.add('${e.media.name}：$err');
        }
      }
    } finally {
      _setBusy(false);
    }
    final cur = firstSelectedEntry;
    if (cur != null) {
      await _loadEntry(cur);
    }
    _setStatus('自动编号完成：成功 $okCount 个，失败 ${errors.length} 个');
    return ApplySummary(ok: okCount, failed: errors.length, errors: errors);
  }

  // -------------------------------------------------------------------------

  void _applySummary(FileEntry e, WriteReport report) {
    final s = report.summary;
    if (s == null) return;
    e.media.tagLabel = s.tagLabel;
    e.media.title = s.title;
    e.media.track = s.track;
    e.media.artist = s.artist;
  }

  void _setBusy(bool value, [String? message]) {
    busy = value;
    if (message != null) statusMessage = message;
    notifyListeners();
  }

  void _setStatus(String message) {
    statusMessage = message;
    notifyListeners();
  }
}
