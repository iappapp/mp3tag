import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mp3tag/core/binio.dart';
import 'package:mp3tag/core/covers.dart';
import 'package:mp3tag/core/errors.dart';
import 'package:mp3tag/core/fields.dart';
import 'package:mp3tag/core/formats/apev2.dart';
import 'package:mp3tag/core/formats/id3v1.dart';
import 'package:mp3tag/core/formats/id3v2.dart';
import 'package:mp3tag/core/model.dart';
import 'package:mp3tag/core/tag_service.dart';

import 'test_helpers.dart';

late Directory tmp;

String writeFile(String name, List<int> data) {
  final f = File('${tmp.path}/$name');
  f.writeAsBytesSync(data, flush: true);
  return f.path;
}

int findBytes(List<int> hay, List<int> needle) {
  outer:
  for (var i = 0; i <= hay.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

int findAscii(List<int> hay, String s) => findBytes(hay, latin1.encode(s));

int readStcoEntry(List<int> bytes) {
  final idx = findAscii(bytes, 'stco');
  final headerStart = idx - 4;
  final bd = ByteData.sublistView(Uint8List.fromList(bytes));
  return bd.getUint32(headerStart + 16, Endian.big);
}

Uint8List riffChunk(String id, List<int> payload) {
  final w = ByteWriter();
  w.bytes(latin1.encode(id));
  w.u32le(payload.length);
  w.bytes(payload);
  if (payload.length & 1 == 1) w.u8(0);
  return w.toBytes();
}

Uint8List makeWav() {
  final fmt = riffChunk('fmt ', List.filled(16, 0));
  final data = riffChunk('data', [1, 2, 3, 4, 5, 6, 7]);
  final info = riffChunk(
      'LIST',
      cat([
        latin1.encode('INFO'),
        riffChunk('INAM', latin1.encode('Old Info Title')),
        riffChunk('ISFT', latin1.encode('tester')),
      ]));
  final body = cat([latin1.encode('WAVE'), fmt, data, info]);
  final w = ByteWriter();
  w.bytes(latin1.encode('RIFF'));
  w.u32le(body.length);
  w.bytes(body);
  return w.toBytes();
}

Uint8List vorbisCommentBlock(List<String> entries, {String vendor = 'test'}) {
  final w = ByteWriter();
  final vb = utf8.encode(vendor);
  w.u32le(vb.length);
  w.bytes(vb);
  w.u32le(entries.length);
  for (final e in entries) {
    final b = utf8.encode(e);
    w.u32le(b.length);
    w.bytes(b);
  }
  return w.toBytes();
}

Uint8List pictureBlock(CoverArt c) {
  final w = ByteWriter();
  w.u32be(c.pictureType);
  final mime = latin1.encode(c.mime);
  w.u32be(mime.length);
  w.bytes(mime);
  final desc = utf8.encode(c.description);
  w.u32be(desc.length);
  w.bytes(desc);
  w.u32be(0);
  w.u32be(0);
  w.u32be(0);
  w.u32be(0);
  w.u32be(c.data.length);
  w.bytes(c.data);
  return w.toBytes();
}

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mp3tag_test_');
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  const svc = TagService();

  group('MP3 / ID3v2', () {
    final audio = [0xFF, 0xFB, 0x90, 0x64, ...List.generate(512, (i) => (i * 13) & 0xFF)];

    test('全新写入全部字段并保持音频字节', () async {
      final path = writeFile('a.mp3', audio);
      final r0 = await svc.read(path);
      expect(r0.container, ContainerKind.mp3);
      expect(readFieldFromFile(r0, TagField.title), isNull);

      final report = await svc.apply(path, changes: {
        TagField.title: '标题 Title',
        TagField.artist: 'A / B',
        TagField.album: '专辑',
        TagField.date: '2024',
        TagField.track: '3/12',
        TagField.genre: 'Rock',
        TagField.comment: 'hello',
        TagField.albumArtist: 'VA',
        TagField.composer: 'Bach / Mozart',
        TagField.disc: '1/2',
        TagField.compilation: '1',
      }, applyCover: true, cover: coverFromBytes(fakeJpeg));
      expect(report.ok, isTrue, reason: report.error);

      final m = await svc.read(path);
      final t = m.tags.first;
      expect(t.kind, TagKind.id3v2);
      expect(readField(t, TagField.title), '标题 Title');
      expect(readField(t, TagField.artist), 'A / B');
      expect(readField(t, TagField.album), '专辑');
      expect(readField(t, TagField.date), '2024');
      expect(readField(t, TagField.track), '3/12');
      expect(readField(t, TagField.genre), 'Rock');
      expect(readField(t, TagField.comment), 'hello');
      expect(readField(t, TagField.albumArtist), 'VA');
      expect(readField(t, TagField.composer), 'Bach / Mozart');
      expect(readField(t, TagField.disc), '1/2');
      expect(readField(t, TagField.compilation), '1');
      expect(readCover(t)!.data, fakeJpeg);

      final fileBytes = File(path).readAsBytesSync();
      expect(fileBytes.sublist(fileBytes.length - audio.length), audio);
      final tagLen =
          Id3v2Codec.tagLengthFromHeader(Uint8List.sublistView(fileBytes, 0, 10))!;
      expect(tagLen + audio.length, fileBytes.length);
    });

    test('更新/清除字段，重复写回幂等', () async {
      final path = writeFile('b.mp3', audio);
      await svc.apply(path, changes: {
        TagField.title: 'Old',
        TagField.comment: 'c',
        TagField.track: '1/10',
      });
      var r = await svc.apply(path, changes: {
        TagField.title: 'New',
        TagField.comment: '',
        TagField.track: '5',
      });
      expect(r.ok, isTrue, reason: r.error);
      final t = (await svc.read(path)).tags.first;
      expect(readField(t, TagField.title), 'New');
      expect(readField(t, TagField.comment), isNull);
      expect(readField(t, TagField.track), '5');

      r = await svc.apply(path, changes: {TagField.title: 'X'});
      expect(r.ok, isTrue, reason: r.error);
      final b1 = File(path).readAsBytesSync();
      r = await svc.apply(path, changes: {TagField.title: 'X'});
      expect(r.ok, isTrue, reason: r.error);
      final b2 = File(path).readAsBytesSync();
      expect(b2, b1); // 相同内容重复写回，字节稳定

      final fileBytes = File(path).readAsBytesSync();
      expect(fileBytes.sublist(fileBytes.length - audio.length), audio);
    });

    test('可选同步 ID3v1：Latin-1 字段写入，非 Latin-1 字段跳过', () async {
      final path = writeFile('c.mp3', audio);
      var r = await svc.apply(
        path,
        changes: {
          TagField.title: 'Hello',
          TagField.artist: 'Artist',
          TagField.track: '7',
          TagField.genre: 'Rock',
          TagField.date: '2020',
        },
        options: const WriteOptions(syncId3v1: true),
      );
      expect(r.ok, isTrue, reason: r.error);
      var m = await svc.read(path);
      var v1 = m.tagOfKind(TagKind.id3v1);
      expect(v1, isNotNull);
      expect(readField(v1!, TagField.title), 'Hello');
      expect(readField(v1, TagField.track), '7');
      expect(readField(v1, TagField.genre), 'Rock');
      expect(readField(v1, TagField.date), '2020');

      r = await svc.apply(
        path,
        changes: {TagField.title: '中文标题', TagField.artist: 'Artist2'},
        options: const WriteOptions(syncId3v1: true),
      );
      expect(r.ok, isTrue, reason: r.error);
      m = await svc.read(path);
      v1 = m.tagOfKind(TagKind.id3v1)!;
      expect(readField(v1, TagField.title), isNull);
      expect(readField(v1, TagField.artist), 'Artist2');
      expect(readField(m.tags.first, TagField.title), '中文标题');

      // 不开启同步：ID3v1 原样保留
      r = await svc.apply(path, changes: {TagField.album: 'Alb'});
      expect(r.ok, isTrue, reason: r.error);
      final v3 = (await svc.read(path)).tagOfKind(TagKind.id3v1)!;
      expect(readField(v3, TagField.artist), 'Artist2');
      expect(readField(v3, TagField.album), isNull);
    });

    test('已有未知帧（TXXX）在写回后保留', () async {
      final txxx = id3FrameV23('TXXX', [0x00, ...latin1.encode('REPLAYGAIN_TRACK_GAIN=1.0dB')]);
      final tit2 = id3FrameV23('TIT2', [0x00, ...latin1.encode('Old')]);
      final path = writeFile('d.mp3', cat([id3Tag(3, [tit2, txxx]), audio]));
      final r = await svc.apply(path, changes: {TagField.title: 'New'});
      expect(r.ok, isTrue, reason: r.error);
      final bytes = File(path).readAsBytesSync();
      expect(findAscii(bytes, 'REPLAYGAIN_TRACK_GAIN=1.0dB') > 0, isTrue);
      expect(readField((await svc.read(path)).tags.first, TagField.title), 'New');
    });

    test('v2.4 标签保持 v2.4 写回', () async {
      final t1 = id3FrameV24('TIT2', [0x03, ...utf8.encode('Old')]);
      final path = writeFile('e.mp3', cat([id3Tag(4, [t1]), audio]));
      final r = await svc.apply(path, changes: {TagField.title: '新的', TagField.date: '2024-01-02'});
      expect(r.ok, isTrue, reason: r.error);
      final bytes = File(path).readAsBytesSync();
      expect(bytes[3], 4);
      final t = (await svc.read(path)).tags.first;
      expect(t.version, '2.4');
      expect(readField(t, TagField.title), '新的');
      expect(readField(t, TagField.date), '2024-01-02');
      expect(t.frames.any((f) => f.id == 'TDRC'), isTrue);
    });

    test('仅 ID3v1 的 MP3 首次保存：已有字段迁移进新 ID3v2', () async {
      final id3v1 = Id3v1Codec.serialize(TagInstance(
        kind: TagKind.id3v1,
        version: '1.1',
        frames: [
          TagFrame('title', TextValue(['Old Title'])),
          TagFrame('artist', TextValue(['Old Artist'])),
          TagFrame('album', TextValue(['Old Album'])),
          TagFrame('year', TextValue(['1999'])),
          TagFrame('track', TextValue(['7'])),
        ],
      ));
      final path = writeFile('v1only.mp3', cat([audio, id3v1]));
      var m = await svc.read(path);
      expect(summarizeModel(m).tagLabel, 'ID3v1');

      final r = await svc.apply(path, changes: {TagField.comment: 'note'});
      expect(r.ok, isTrue, reason: r.error);
      expect(r.summary?.tagLabel, 'ID3v2.3');
      m = await svc.read(path);
      // 未改动的字段不再“消失”
      expect(readFieldFromFile(m, TagField.title), 'Old Title');
      expect(readFieldFromFile(m, TagField.artist), 'Old Artist');
      expect(readFieldFromFile(m, TagField.album), 'Old Album');
      expect(readFieldFromFile(m, TagField.date), '1999');
      expect(readFieldFromFile(m, TagField.track), '7');
      expect(readFieldFromFile(m, TagField.comment), 'note');
      // 旧 ID3v1 原样保留，音频不变
      final bytes = File(path).readAsBytesSync();
      expect(bytes.sublist(bytes.length - 128), id3v1);
    });

    test('v2.4 帧长未用 syncsafe 的旧文件也能读取并正常改写', () async {
      // TXXX 负载 200 字节：普通大端长度 0x000000C8 不是合法 syncsafe
      final bigPayload = [0x03, ...utf8.encode('K=${'x' * 198}')];
      final plainSize = ByteWriter()
        ..bytes(latin1.encode('TXXX'))
        ..u32be(bigPayload.length)
        ..u16be(0)
        ..bytes(bigPayload);
      final tit = id3FrameV24('TIT2', [0x03, ...utf8.encode('Legacy V24')]);
      final path = writeFile('v24plain.mp3',
          cat([id3Tag(4, [tit, plainSize.toBytes()]), audio]));
      var m = await svc.read(path);
      expect(readFieldFromFile(m, TagField.title), 'Legacy V24');
      expect(m.tags.first.frames.any((f) => f.id == 'TXXX'), isTrue);

      final r = await svc.apply(path, changes: {TagField.title: 'Fixed'});
      expect(r.ok, isTrue, reason: r.error);
      m = await svc.read(path);
      expect(readFieldFromFile(m, TagField.title), 'Fixed');
      expect(File(path).readAsBytesSync()[3], 4); // 仍是 v2.4
    });

    test('仅尾部 APEv2 的 MP3：摘要显示 APEv2，首次保存迁移进 ID3v2', () async {
      final ape = Apev2Codec.serialize(TagInstance(
        kind: TagKind.apev2,
        version: '2000',
        frames: [
          TagFrame('Title', TextValue(['Ape Title'])),
          TagFrame('Artist', TextValue(['Ape Artist'])),
        ],
      ));
      final path = writeFile('apeonly.mp3', cat([audio, ape]));
      var m = await svc.read(path);
      expect(summarizeModel(m).tagLabel, 'APEv2');
      expect(readFieldFromFile(m, TagField.title), 'Ape Title');

      final r = await svc.apply(path, changes: {TagField.comment: 'note'});
      expect(r.ok, isTrue, reason: r.error);
      expect(r.summary?.tagLabel, 'ID3v2.3');
      m = await svc.read(path);
      expect(readFieldFromFile(m, TagField.title), 'Ape Title');
      expect(readFieldFromFile(m, TagField.artist), 'Ape Artist');
      expect(readFieldFromFile(m, TagField.comment), 'note');
      // 原 APE 尾部原样保留
      final bytes = File(path).readAsBytesSync();
      expect(bytes.sublist(bytes.length - ape.length), ape);
    });

    test('TDRC 与 TYER 并存时日期优先取 TDRC，不拼接', () async {
      final tag = id3Tag(3, [
        id3FrameV23('TYER', [0x00, ...latin1.encode('2005')]),
        id3FrameV23('TDRC', [0x00, ...latin1.encode('2005-06-01')]),
      ]);
      final path = writeFile('dates.mp3', cat([tag, audio]));
      final m = await svc.read(path);
      expect(readFieldFromFile(m, TagField.date), '2005-06-01');
    });

    test('非前置类型 APIC 兜底显示，删除封面时一并清除', () async {
      final apic = ByteWriter()
        ..u8(0)
        ..bytes(latin1.encode('image/png'))
        ..u8(0)
        ..u8(0) // pictureType = Other
        ..u8(0) // 空描述终止符
        ..bytes(fakePng);
      final picFrame = id3FrameV23('APIC', apic.toBytes());
      final tit = id3FrameV23('TIT2', [0x00, ...latin1.encode('With Pic')]);
      final path = writeFile('apic0.mp3', cat([id3Tag(3, [tit, picFrame]), audio]));
      var m = await svc.read(path);
      expect(readCoverFromFile(m)?.data, fakePng);

      final r = await svc.apply(path, applyCover: true);
      expect(r.ok, isTrue, reason: r.error);
      m = await svc.read(path);
      expect(readCoverFromFile(m), isNull);
      expect(findAscii(File(path).readAsBytesSync(), 'APIC'), -1);
    });
  });

  group('FLAC', () {
    const audio = [0xFF, 0xF8, 0x69, 0x0C, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10];

    test('写入/更新/封面/未知块保留/音频不变', () async {
      final appBlock = flacBlock(2, [...latin1.encode('APPL'), 1, 2, 3, 4], last: false);
      final path = writeFile('a.flac', makeFlac(audio: audio, extraBlock: appBlock));
      var m = await svc.read(path);
      expect(m.container, ContainerKind.flac);
      expect(m.tags.first.kind, TagKind.vorbis);
      expect(readField(m.tags.first, TagField.title), isNull);

      final r = await svc.apply(path, changes: {
        TagField.title: 'FLAC 标题',
        TagField.artist: 'X / Y',
        TagField.album: 'Alb',
        TagField.date: '2021',
        TagField.track: '2/9',
        TagField.genre: 'Jazz',
        TagField.comment: 'note',
        TagField.albumArtist: 'AA',
        TagField.composer: 'C',
        TagField.disc: '1/1',
        TagField.compilation: '1',
      }, applyCover: true, cover: coverFromBytes(fakePng));
      expect(r.ok, isTrue, reason: r.error);

      m = await svc.read(path);
      final t = m.tags.first;
      expect(readField(t, TagField.title), 'FLAC 标题');
      expect(readField(t, TagField.artist), 'X / Y');
      expect(readField(t, TagField.album), 'Alb');
      expect(readField(t, TagField.date), '2021');
      expect(readField(t, TagField.track), '2/9');
      expect(readField(t, TagField.genre), 'Jazz');
      expect(readField(t, TagField.comment), 'note');
      expect(readField(t, TagField.albumArtist), 'AA');
      expect(readField(t, TagField.composer), 'C');
      expect(readField(t, TagField.disc), '1/1');
      expect(readField(t, TagField.compilation), '1');
      final cover = readCover(t)!;
      expect(cover.data, fakePng);
      expect(cover.mime, 'image/png');

      final bytes = File(path).readAsBytesSync();
      expect(bytes.sublist(bytes.length - audio.length), audio);
      expect(containsAscii(bytes, 'APPL'), isTrue);

      final r2 = await svc.apply(path, applyCover: true);
      expect(r2.ok, isTrue, reason: r2.error);
      final after = await svc.read(path);
      expect(readCover(after.tags.first), isNull);
      expect(readField(after.tags.first, TagField.title), 'FLAC 标题');
    });

    test('只改文字字段时保留 base64 注释封面（升格为原生 PICTURE 块）', () async {
      final pic = pictureBlock(CoverArt(fakePng, mime: 'image/png', pictureType: 3));
      final vc = vorbisCommentBlock([
        'TITLE=Old',
        'METADATA_BLOCK_PICTURE=${base64Encode(pic)}',
      ]);
      final w = ByteWriter();
      w.bytes(latin1.encode('fLaC'));
      w.bytes(flacBlock(0, Uint8List(34), last: false));
      w.bytes(flacBlock(4, vc, last: false));
      w.bytes(flacBlock(1, Uint8List(8), last: true));
      w.bytes(audio);
      final path = writeFile('legacy_keep.flac', w.toBytes());

      final r = await svc.apply(path, changes: {TagField.title: 'New'});
      expect(r.ok, isTrue, reason: r.error);
      var m = await svc.read(path);
      expect(readField(m.tags.first, TagField.title), 'New');
      var cover = readCover(m.tags.first);
      expect(cover, isNotNull);
      expect(cover!.data, fakePng);
      expect(cover.mime, 'image/png');
      final bytes = File(path).readAsBytesSync();
      expect(containsAscii(bytes, 'METADATA_BLOCK_PICTURE'), isFalse);
      expect(bytes.sublist(bytes.length - audio.length), audio);

      // 再改一次其它字段，封面仍在
      final r2 = await svc.apply(path, changes: {TagField.artist: 'A'});
      expect(r2.ok, isTrue, reason: r2.error);
      m = await svc.read(path);
      cover = readCover(m.tags.first);
      expect(cover, isNotNull);
      expect(cover!.data, fakePng);
    });

    test('兼容 base64 METADATA_BLOCK_PICTURE 注释封面', () async {
      final pic = pictureBlock(CoverArt(fakePng, mime: 'image/png', pictureType: 3));
      final vc = vorbisCommentBlock([
        'TITLE=Legacy',
        'METADATA_BLOCK_PICTURE=${base64Encode(pic)}',
      ]);
      final w = ByteWriter();
      w.bytes(latin1.encode('fLaC'));
      w.bytes(flacBlock(0, Uint8List(34), last: false));
      w.bytes(flacBlock(4, vc, last: false));
      w.bytes(flacBlock(1, Uint8List(8), last: true));
      w.bytes(audio);
      final path = writeFile('legacy.flac', w.toBytes());

      var m = await svc.read(path);
      expect(readField(m.tags.first, TagField.title), 'Legacy');
      expect(readCover(m.tags.first)!.data, fakePng);

      final r = await svc.apply(path, applyCover: true, cover: coverFromBytes(fakeJpeg));
      expect(r.ok, isTrue, reason: r.error);
      m = await svc.read(path);
      expect(readCover(m.tags.first)!.data, fakeJpeg);
      final bytes = File(path).readAsBytesSync();
      expect(containsAscii(bytes, 'METADATA_BLOCK_PICTURE'), isFalse);
      expect(bytes.sublist(bytes.length - audio.length), audio);
    });

    test('Vorbis 多值/别名读取', () async {
      final vc = vorbisCommentBlock([
        'ARTIST=A',
        'ARTIST=B',
        'ALBUM ARTIST=VA',
        'TRACKNUMBER=3/12',
        'YEAR=1998',
      ]);
      final w = ByteWriter();
      w.bytes(latin1.encode('fLaC'));
      w.bytes(flacBlock(0, Uint8List(34), last: false));
      w.bytes(flacBlock(4, vc, last: true));
      w.bytes(audio);
      final path = writeFile('multi.flac', w.toBytes());
      final t = (await svc.read(path)).tags.first;
      expect(readField(t, TagField.artist), 'A / B');
      expect(readField(t, TagField.albumArtist), 'VA');
      expect(readField(t, TagField.track), '3/12');
      expect(readField(t, TagField.date), '1998');
    });
    test('非前置类型 PICTURE 兜底显示，删除封面时一并清除', () async {
      final pic = pictureBlock(CoverArt(fakePng, mime: 'image/png', pictureType: 4));
      final vc = vorbisCommentBlock(['TITLE=Back']);
      final w = ByteWriter();
      w.bytes(latin1.encode('fLaC'));
      w.bytes(flacBlock(0, Uint8List(34), last: false));
      w.bytes(flacBlock(4, vc, last: false));
      w.bytes(flacBlock(6, pic, last: false));
      w.bytes(flacBlock(1, Uint8List(8), last: true));
      w.bytes(audio);
      final path = writeFile('back.flac', w.toBytes());
      var m = await svc.read(path);
      expect(readCoverFromFile(m)?.data, fakePng);

      final r = await svc.apply(path, applyCover: true);
      expect(r.ok, isTrue, reason: r.error);
      m = await svc.read(path);
      expect(readCoverFromFile(m), isNull);
      expect(findAscii(File(path).readAsBytesSync(), 'PICTURE'), -1);
    });
  });

  group('MP4', () {
    test('moov 前置：写入全部字段/封面并修补 stco', () async {
      final path = writeFile('a.m4a', makeMp4(moovFirst: true));
      var m = await svc.read(path);
      expect(m.container, ContainerKind.mp4);
      final r = await svc.apply(path, changes: {
        TagField.title: '标题',
        TagField.artist: 'A',
        TagField.album: 'Alb',
        TagField.date: '2023',
        TagField.track: '4/10',
        TagField.genre: 'Pop',
        TagField.comment: 'c',
        TagField.albumArtist: 'AA',
        TagField.composer: 'Comp',
        TagField.disc: '2/2',
        TagField.compilation: '1',
      }, applyCover: true, cover: coverFromBytes(fakeJpeg));
      expect(r.ok, isTrue, reason: r.error);

      m = await svc.read(path);
      final t = m.tags.first;
      expect(readField(t, TagField.title), '标题');
      expect(readField(t, TagField.artist), 'A');
      expect(readField(t, TagField.album), 'Alb');
      expect(readField(t, TagField.date), '2023');
      expect(readField(t, TagField.track), '4/10');
      expect(readField(t, TagField.genre), 'Pop');
      expect(readField(t, TagField.comment), 'c');
      expect(readField(t, TagField.albumArtist), 'AA');
      expect(readField(t, TagField.composer), 'Comp');
      expect(readField(t, TagField.disc), '2/2');
      expect(readField(t, TagField.compilation), '1');
      expect(readCover(t)!.data, fakeJpeg);

      final bytes = File(path).readAsBytesSync();
      final mdatHeaderPos = findAscii(bytes, 'mdat') - 4;
      final payload = bytes.sublist(
          mdatHeaderPos + 8, mdatHeaderPos + 8 + mp4MdatPayload.length);
      expect(payload, mp4MdatPayload);
      expect(readStcoEntry(bytes), mdatHeaderPos + 8);

      // 清除封面与合辑
      final r2 = await svc.apply(
        path,
        changes: {TagField.compilation: '', TagField.track: '5'},
        applyCover: true,
      );
      expect(r2.ok, isTrue, reason: r2.error);
      final t2 = (await svc.read(path)).tags.first;
      expect(readCover(t2), isNull);
      expect(readField(t2, TagField.compilation), isNull);
      expect(readField(t2, TagField.track), '5');
      final bytes2 = File(path).readAsBytesSync();
      expect(readStcoEntry(bytes2), findAscii(bytes2, 'mdat') - 4 + 8);
      final mdatHeaderPos2 = findAscii(bytes2, 'mdat') - 4;
      expect(bytes2.sublist(mdatHeaderPos2 + 8, mdatHeaderPos2 + 8 + mp4MdatPayload.length),
          mp4MdatPayload);
    });

    test('moov 在尾部：stco 偏移保持不变', () async {
      final path = writeFile('b.m4a', makeMp4(moovFirst: false));
      final before = File(path).readAsBytesSync();
      final stcoBefore = readStcoEntry(before);
      final r = await svc.apply(path, changes: {TagField.title: 'T', TagField.track: '1/3'});
      expect(r.ok, isTrue, reason: r.error);
      final after = File(path).readAsBytesSync();
      expect(readStcoEntry(after), stcoBefore);
      final mdatHeaderPos = findAscii(after, 'mdat') - 4;
      expect(stcoBefore, mdatHeaderPos + 8);
      final t = (await svc.read(path)).tags.first;
      expect(readField(t, TagField.title), 'T');
      expect(readField(t, TagField.track), '1/3');
    });

    test('已有 ilst 的未知项（©lyr / freeform ----）原样保留', () async {
      final ilst = box('ilst', cat([
        ilstItem('©lyr', dataAtom(1, utf8.encode('原始歌词'))),
        box(
            '----',
            cat([
              box('mean', latin1.encode('com.apple.iTunes')),
              box('name', latin1.encode('TEST')),
              dataAtom(1, utf8.encode('ffvalue')),
            ])),
      ]));
      final path = writeFile('c.m4a', makeMp4(moovFirst: true, ilst: ilst));
      var m = await svc.read(path);
      expect(m.tags.first.frames.length, 2);
      expect(m.tags.first.frames.every((f) => f.meta['rawItem'] == true), isTrue);
      final r = await svc.apply(path, changes: {TagField.title: 'New'});
      expect(r.ok, isTrue, reason: r.error);
      final bytes = File(path).readAsBytesSync();
      expect(findBytes(bytes, utf8.encode('原始歌词')) > 0, isTrue);
      expect(findBytes(bytes, utf8.encode('ffvalue')) > 0, isTrue);
      m = await svc.read(path);
      expect(readField(m.tags.first, TagField.title), 'New');
      expect(m.tags.first.frames.length, 3);
    });

    test('损坏的 moov 尺寸抛 CorruptFile', () async {
      final ftyp = box('ftyp', latin1.encode('M4A '));
      final w = ByteWriter();
      w.u32be(9999);
      w.bytes(latin1.encode('moov'));
      final path = writeFile('bad.m4a', cat([ftyp, w.toBytes()]));
      await expectLater(svc.read(path), throwsA(isA<CorruptFile>()));
    });
    test('MP4 文本 data 类型 2（UTF-16 BOM）可正确解码', () async {
      final utf16 = [0xFE, 0xFF, for (final c in '旧标题'.codeUnits) ...[c >> 8, c & 0xFF]];
      final ilst = box('ilst', cat([ilstItem('©nam', dataAtom(2, utf16))]));
      final path = writeFile('utf16.m4a', makeMp4(moovFirst: true, ilst: ilst));
      final m = await svc.read(path);
      expect(readFieldFromFile(m, TagField.title), '旧标题');
    });

    test('无 ilst 的 MP4 摘要为无标签，首次写入后为 MP4', () async {
      final path = writeFile('empty.m4a', makeMp4(moovFirst: true));
      var m = await svc.read(path);
      expect(summarizeModel(m).tagLabel, '无标签');
      final r = await svc.apply(path, changes: {TagField.title: 'T'});
      expect(r.ok, isTrue, reason: r.error);
      expect(r.summary?.tagLabel, 'MP4');
      m = await svc.read(path);
      expect(summarizeModel(m).tagLabel, 'MP4');
      expect(readFieldFromFile(m, TagField.title), 'T');
    });
  });

  group('APE', () {
    const audio = [0x11, 0x22, 0x33, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];

    test('写入 APEv2 并保留音频与尾部 ID3v1', () async {
      final id3v1 = Id3v1Codec.serialize(TagInstance(
        kind: TagKind.id3v1,
        version: '1.1',
        frames: [
          TagFrame('title', TextValue(['OldTitle'])),
          TagFrame('artist', TextValue(['OldArtist'])),
          TagFrame('track', TextValue(['3'])),
        ],
      ));
      final path = writeFile('a.ape', cat([latin1.encode('MAC '), audio, id3v1]));
      var m = await svc.read(path);
      expect(m.container, ContainerKind.ape);
      expect(m.tagOfKind(TagKind.id3v1), isNotNull);
      // 没有 APEv2 标签时回退到 ID3v1 读取
      expect(readFieldFromFile(m, TagField.title), 'OldTitle');

      final r = await svc.apply(path, changes: {
        TagField.title: 'APE 标题',
        TagField.artist: 'A / B',
        TagField.album: 'Alb',
        TagField.date: '1999',
        TagField.track: '3/8',
        TagField.genre: 'Metal',
        TagField.comment: 'note',
        TagField.albumArtist: 'AA',
        TagField.composer: 'C',
        TagField.disc: '1/2',
        TagField.compilation: '1',
      }, applyCover: true, cover: coverFromBytes(fakeJpeg));
      expect(r.ok, isTrue, reason: r.error);

      m = await svc.read(path);
      final t = m.tags.first;
      expect(t.kind, TagKind.apev2);
      expect(readField(t, TagField.title), 'APE 标题');
      expect(readField(t, TagField.artist), 'A / B');
      expect(readField(t, TagField.album), 'Alb');
      expect(readField(t, TagField.date), '1999');
      expect(readField(t, TagField.track), '3/8');
      expect(readField(t, TagField.genre), 'Metal');
      expect(readField(t, TagField.comment), 'note');
      expect(readField(t, TagField.albumArtist), 'AA');
      expect(readField(t, TagField.composer), 'C');
      expect(readField(t, TagField.disc), '1/2');
      expect(readField(t, TagField.compilation), '1');
      expect(readCover(t)!.data, fakeJpeg);
      expect(readCover(t)!.mime, 'image/jpeg');

      final bytes = File(path).readAsBytesSync();
      expect(bytes.sublist(bytes.length - 128), id3v1);
      final footerPos = bytes.length - 128 - 32;
      final tagSize = ByteData.sublistView(Uint8List.fromList(bytes))
          .getUint32(footerPos + 12, Endian.little);
      final apeStart = footerPos - (tagSize - 32) - 32;
      expect(bytes.sublist(4, apeStart), audio);

      // 更新已有键
      final r2 = await svc.apply(path, changes: {TagField.title: 'Updated', TagField.comment: ''});
      expect(r2.ok, isTrue, reason: r2.error);
      final t2 = (await svc.read(path)).tags.first;
      expect(readField(t2, TagField.title), 'Updated');
      expect(readField(t2, TagField.comment), isNull);
      expect(readField(t2, TagField.artist), 'A / B');
    });

    test('ID3v1 独立解析/序列化', () {
      final raw = Id3v1Codec.serialize(TagInstance(
        kind: TagKind.id3v1,
        version: '1.1',
        frames: [
          TagFrame('title', TextValue(['T'])),
          TagFrame('track', TextValue(['9'])),
          TagFrame('genre', TextValue(['Rock'])),
        ],
      ));
      expect(raw.length, 128);
      final parsed = Id3v1Codec.parse(raw);
      expect(readField(parsed, TagField.title), 'T');
      expect(readField(parsed, TagField.track), '9');
      expect(readField(parsed, TagField.genre), 'Rock');
      expect(parsed.version, '1.1');
    });
    test('仅 ID3v1 的 APE 首次保存：已有字段迁移进新 APEv2', () async {
      final id3v1 = Id3v1Codec.serialize(TagInstance(
        kind: TagKind.id3v1,
        version: '1.1',
        frames: [
          TagFrame('title', TextValue(['Old Title'])),
          TagFrame('artist', TextValue(['Old Artist'])),
          TagFrame('album', TextValue(['Old Album'])),
        ],
      ));
      final path = writeFile('v1only.ape', cat([latin1.encode('MAC '), audio, id3v1]));
      expect(summarizeModel(await svc.read(path)).tagLabel, 'ID3v1');

      final r = await svc.apply(path, changes: {TagField.comment: 'note'});
      expect(r.ok, isTrue, reason: r.error);
      expect(r.summary?.tagLabel, 'APEv2');
      final m = await svc.read(path);
      expect(readFieldFromFile(m, TagField.title), 'Old Title');
      expect(readFieldFromFile(m, TagField.artist), 'Old Artist');
      expect(readFieldFromFile(m, TagField.album), 'Old Album');
      expect(readFieldFromFile(m, TagField.comment), 'note');
      final bytes = File(path).readAsBytesSync();
      expect(bytes.sublist(bytes.length - 128), id3v1);
    });
  });

  group('WAV', () {
    test('INFO 读取兜底 + ID3 chunk 写入 + 镜像 + data 不变', () async {
      final original = makeWav();
      final path = writeFile('a.wav', original);
      var m = await svc.read(path);
      expect(m.container, ContainerKind.wav);
      expect(readFieldFromFile(m, TagField.title), 'Old Info Title');
      expect(readFieldFromFile(m, TagField.genre), isNull);

      final r = await svc.apply(path, changes: {
        TagField.title: '新标题',
        TagField.artist: 'Artist',
        TagField.date: '2020',
        TagField.track: '5',
      });
      expect(r.ok, isTrue, reason: r.error);

      m = await svc.read(path);
      expect(readFieldFromFile(m, TagField.title), '新标题');
      expect(readFieldFromFile(m, TagField.artist), 'Artist');
      expect(readFieldFromFile(m, TagField.date), '2020');
      expect(readFieldFromFile(m, TagField.track), '5');

      final bytes = File(path).readAsBytesSync();
      final bd = ByteData.sublistView(Uint8List.fromList(bytes));
      expect(bd.getUint32(4, Endian.little), bytes.length - 8);
      final dataIdx = findAscii(bytes, 'data'); // RIFF chunk = fourcc + size + payload
      expect(bytes.sublist(dataIdx + 8, dataIdx + 8 + 7), [1, 2, 3, 4, 5, 6, 7]);
      expect(findAscii(bytes, 'ID3 ') > 0, isTrue);

      final info = m.tagOfKind(TagKind.riffInfo)!;
      expect(readField(info, TagField.artist), 'Artist');
      expect(readField(info, TagField.title), isNull); // 非 CP1252 → 不镜像
      expect(readField(info, TagField.date), '2020');
      expect(readField(info, TagField.track), '5');
      expect(containsAscii(bytes, 'tester'), isTrue); // 未知 INFO 子块保留
    });

    test('data 块尺寸越界 → CorruptFile，apply 返回失败报告', () async {
      final w = ByteWriter();
      w.bytes(latin1.encode('RIFF'));
      w.u32le(0x1000);
      w.bytes(latin1.encode('WAVE'));
      w.bytes(latin1.encode('data'));
      w.u32le(999999);
      w.zeros(16);
      final path = writeFile('bad.wav', w.toBytes());
      await expectLater(svc.read(path), throwsA(isA<CorruptFile>()));
      final report = await svc.apply(path, changes: {TagField.title: 'X'});
      expect(report.ok, isFalse);
      expect(report.error, isNotNull);
      // 原文件未被破坏
      expect(File(path).readAsBytesSync().length, 12 + 8 + 16);
    });
    test('仅 INFO 的 WAV 只改一个字段：其余 INFO 字段迁移进 ID3 不丢失', () async {
      final info = riffChunk('LIST', cat([
        latin1.encode('INFO'),
        riffChunk('INAM', latin1.encode('Old Info Title')),
        riffChunk('IART', latin1.encode('Old Artist')),
        riffChunk('IPRD', latin1.encode('Old Album')),
        riffChunk('ITRK', latin1.encode('3')),
      ]));
      final body = cat([
        latin1.encode('WAVE'),
        riffChunk('fmt ', List.filled(16, 0)),
        riffChunk('data', [1, 2, 3, 4]),
        info,
      ]);
      final w = ByteWriter()
        ..bytes(latin1.encode('RIFF'))
        ..u32le(body.length)
        ..bytes(body);
      final path = writeFile('infoonly.wav', w.toBytes());
      var m = await svc.read(path);
      expect(summarizeModel(m).tagLabel, 'INFO');

      final r = await svc.apply(path, changes: {TagField.title: 'New Title'});
      expect(r.ok, isTrue, reason: r.error);
      expect(r.summary?.tagLabel, 'ID3v2.3');
      m = await svc.read(path);
      expect(readFieldFromFile(m, TagField.title), 'New Title');
      expect(readFieldFromFile(m, TagField.artist), 'Old Artist');
      expect(readFieldFromFile(m, TagField.album), 'Old Album');
      expect(readFieldFromFile(m, TagField.track), '3');
      final bytes = File(path).readAsBytesSync();
      final dataIdx = findAscii(bytes, 'data');
      expect(bytes.sublist(dataIdx + 8, dataIdx + 12), [1, 2, 3, 4]);
    });
  });

  group('AAC (ADTS)', () {
    const audio = [0xFF, 0xF1, 0x50, 0x80, 0x02, 0x1F, 0xFC, 1, 2, 3, 4, 5, 6, 7];

    test('无标签 ADTS 摘要为无标签，首次写入 ID3v2 后重读正常', () async {
      final path = writeFile('a.aac', audio);
      var m = await svc.read(path);
      expect(m.container, ContainerKind.aacAdts);
      expect(summarizeModel(m).tagLabel, '无标签');

      final r = await svc.apply(path,
          changes: {TagField.title: 'AAC 标题', TagField.artist: 'AA'});
      expect(r.ok, isTrue, reason: r.error);
      expect(r.summary?.tagLabel, 'ID3v2.3');
      m = await svc.read(path);
      expect(summarizeModel(m).tagLabel, 'ID3v2.3');
      expect(readFieldFromFile(m, TagField.title), 'AAC 标题');
      expect(readFieldFromFile(m, TagField.artist), 'AA');
      final bytes = File(path).readAsBytesSync();
      expect(bytes.sublist(bytes.length - audio.length), audio);
    });
  });

  group('通用', () {
    test('无法识别的文件 → apply 返回失败', () async {
      final path = writeFile('bad.flac', latin1.encode('not a flac file at all'));
      final report = await svc.apply(path, changes: {TagField.title: 'X'});
      expect(report.ok, isFalse);
      expect(report.error, contains('fLaC'));
    });

    test('不存在的文件 → 失败报告', () async {
      final report = await svc.apply('${tmp.path}/missing.mp3', changes: {TagField.title: 'X'});
      expect(report.ok, isFalse);
    });

    test('扫描目录过滤扩展名', () {
      tmp.createSync(recursive: true);
      writeFile('one.mp3', [0]);
      writeFile('two.M4A', [0]);
      writeFile('three.flac', [0]);
      writeFile('four.ape', [0]);
      writeFile('five.wav', [0]);
      writeFile('six.txt', [0]);
      Directory('${tmp.path}/sub').createSync();
      File('${tmp.path}/sub/seven.opus').writeAsBytesSync([0]);
      File('${tmp.path}/sub/eight.mp3').writeAsBytesSync([0]);
      final result = scanDirectoryInIsolate(tmp.path);
      final names = result.map((e) => e['name']).toSet();
      expect(names, containsAll(['one.mp3', 'two.M4A', 'three.flac', 'four.ape', 'five.wav', 'eight.mp3']));
      expect(names.contains('six.txt'), isFalse);
      expect(names.contains('seven.opus'), isFalse);
    });

    test('scanDirectoryWithTags 读取列表摘要', () async {
      final sub = Directory('${tmp.path}/list')..createSync(recursive: true);
      final p1 = File('${sub.path}/a.mp3')..writeAsBytesSync([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3]);
      File('${sub.path}/b.flac').writeAsBytesSync(makeFlac());
      File('${sub.path}/c.flac').writeAsBytesSync([1, 2, 3, 4]);
      final r = await svc.apply(p1.path, changes: {
        TagField.title: 'Song A',
        TagField.artist: 'Artist A',
        TagField.track: '2/10',
      });
      expect(r.ok, isTrue, reason: r.error);
      expect(r.summary?.tagLabel, 'ID3v2.3');
      expect(r.summary?.title, 'Song A');

      final rows = await scanDirectoryWithTags(tmp.path);
      final byName = {for (final row in rows) row['name']!: row};
      expect(byName['a.mp3']!['tag'], 'ID3v2.3');
      expect(byName['a.mp3']!['title'], 'Song A');
      expect(byName['a.mp3']!['track'], '2/10');
      expect(byName['a.mp3']!['artist'], 'Artist A');
      expect(byName['a.mp3']!['error'], '');
      expect(int.parse(byName['a.mp3']!['size']!), greaterThan(0));
      expect(byName['b.flac']!['tag'], '无标签'); // 没有任何 VORBIS_COMMENT 块
      expect(byName['b.flac']!['title'], '');
      expect(byName['c.flac']!['tag'], '损坏');
      expect(byName['c.flac']!['error'], isNotEmpty);
    });

    test('scanPathsWithTags 混合添加文件与文件夹', () async {
      final album = Directory('${tmp.path}/mix/album')..createSync(recursive: true);
      final loose = Directory('${tmp.path}/loose')..createSync(recursive: true);
      final mp3 = File('${album.path}/a.mp3')..writeAsBytesSync([0xFF, 0xFB, 0x90, 0x64, 1, 2, 3]);
      File('${album.path}/notes.txt').writeAsStringSync('not audio');
      final flac = File('${loose.path}/b.flac')..writeAsBytesSync(makeFlac());
      final txt = File('${loose.path}/readme.txt')..writeAsStringSync('skip me');
      final r = await svc.apply(mp3.path, changes: {TagField.title: '文件夹里的歌'});
      expect(r.ok, isTrue, reason: r.error);
      final rFlac = await svc.apply(flac.path, changes: {TagField.title: '散文件'});
      expect(rFlac.ok, isTrue, reason: rFlac.error);
      expect(rFlac.summary?.tagLabel, 'Vorbis');

      final rows = await scanPathsWithTags([
        '${tmp.path}/mix',
        flac.path,
        txt.path,
        '${tmp.path}/不存在',
      ]);
      expect(rows.map((e) => e['name']).toList(), ['a.mp3', 'b.flac']);
      expect(rows[0]['relPath'], 'mix/album');
      expect(rows[0]['title'], '文件夹里的歌');
      expect(rows[0]['tag'], 'ID3v2.3');
      expect(rows[1]['relPath'], loose.path);
      expect(rows[1]['tag'], 'Vorbis');
      expect(rows[1]['title'], '散文件');
      expect(int.parse(rows[1]['size']!), greaterThan(0));
    });

    test('图片探测与尺寸解析', () {
      expect(sniffImageMime(fakePng), 'image/png');
      expect(sniffImageMime(fakeJpeg), 'image/jpeg');
      expect(imageSize(fakePng), (width: 2, height: 3));
      expect(imageSize(fakeJpeg), (width: 2, height: 3));
      expect(validateCoverBytes(fakePng), isNull);
      expect(validateCoverBytes(Uint8List.fromList([1, 2, 3])), isNotNull);
      expect(describeCover(fakePng), contains('image/png'));
    });
  });
}
