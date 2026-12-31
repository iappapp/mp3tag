import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mp3tag/core/binio.dart';
import 'package:mp3tag/core/errors.dart';
import 'package:mp3tag/core/formats/id3v2.dart';
import 'package:mp3tag/core/model.dart';

import 'test_helpers.dart';

void main() {
  group('ID3v2 解析', () {
    test('v2.3 文本/UTF-16/COMM/APIC/未知帧透传', () {
      final unknownPayload = [0x00, ...latin1.encode('REPLAYGAIN_TRACK_GAIN=1.0dB')];
      final title = id3FrameV23('TIT2', [0x00, ...latin1.encode('Hello')]);
      final artist = id3FrameV23('TPE1', [0x01, ...utf16leWithBom('周杰伦')]);
      final unknown = id3FrameV23('TXXX', unknownPayload);
      final comm = id3FrameV23(
          'COMM', [0x00, ...latin1.encode('eng'), 0x00, ...latin1.encode('my comment')]);
      final apic = id3FrameV23('APIC',
          [0x00, ...latin1.encode('image/jpeg'), 0x00, 0x03, 0x00, ...fakeJpeg]);
      final tag = id3Tag(3, [title, artist, unknown, comm, apic], padding: 16);
      final res = Id3v2Codec.parse(tag);
      expect(res.totalLength, tag.length);
      expect(res.tag.version, '2.3');
      expect((res.tag.firstWhere((f) => f.id == 'TIT2')!.value as TextValue).values,
          ['Hello']);
      expect((res.tag.firstWhere((f) => f.id == 'TPE1')!.value as TextValue).values,
          ['周杰伦']);
      final u = res.tag.firstWhere((f) => f.id == 'TXXX')!;
      expect(u.isRawPassthrough, isTrue);
      expect((u.value as BinaryValue).data, unknownPayload);
      final c = res.tag.firstWhere((f) => f.id == 'COMM')!;
      expect((c.value as CommentValue).lang, 'eng');
      expect((c.value as CommentValue).text, 'my comment');
      final p = res.tag.firstWhere((f) => f.id == 'APIC')!;
      final cover = (p.value as PictureValue).cover;
      expect(cover.mime, 'image/jpeg');
      expect(cover.pictureType, 3);
      expect(cover.data, fakeJpeg);

      // 序列化再解析
      final out = Id3v2Codec.serialize(res.tag, padding: 8);
      final again = Id3v2Codec.parse(out).tag;
      expect((again.firstWhere((f) => f.id == 'TIT2')!.value as TextValue).values,
          ['Hello']);
      expect((again.firstWhere((f) => f.id == 'TPE1')!.value as TextValue).values,
          ['周杰伦']);
      expect((again.firstWhere((f) => f.id == 'TXXX')!.value as BinaryValue).data,
          unknownPayload);
      expect((again.firstWhere((f) => f.id == 'COMM')!.value as CommentValue).text,
          'my comment');
      expect((again.firstWhere((f) => f.id == 'APIC')!.value as PictureValue).cover.data,
          fakeJpeg);
    });

    test('v2.4 syncsafe 帧长与多值文本', () {
      final t1 = id3FrameV24('TIT2', [0x03, ...utf8.encode('标题')]);
      final t2 = id3FrameV24('TPE1', [0x03, ...utf8.encode('A\x00B')]);
      final longText = List.filled(200, 0x41); // 200 个 'A'，帧长 > 127 必须 syncsafe
      final comm = id3FrameV24('COMM', [0x00, ...latin1.encode('eng'), 0x00, ...longText]);
      final tag = id3Tag(4, [t1, t2, comm]);
      final parsed = Id3v2Codec.parse(tag).tag;
      expect(parsed.version, '2.4');
      expect((parsed.firstWhere((f) => f.id == 'TIT2')!.value as TextValue).values, ['标题']);
      expect((parsed.firstWhere((f) => f.id == 'TPE1')!.value as TextValue).values, ['A', 'B']);
      expect((parsed.firstWhere((f) => f.id == 'COMM')!.value as CommentValue).text.length, 200);

      final out = Id3v2Codec.serialize(parsed, padding: 0);
      expect(out[3], 4);
      final again = Id3v2Codec.parse(out).tag;
      expect((again.firstWhere((f) => f.id == 'TPE1')!.value as TextValue).values, ['A', 'B']);
      expect((again.firstWhere((f) => f.id == 'COMM')!.value as CommentValue).text.length, 200);
    });

    test('v2.2 升格为 v2.3（TT2/PIC）', () {
      final tt2 = id3FrameV22('TT2', [0x00, ...latin1.encode('Old Title')]);
      final pic = id3FrameV22('PIC', [0x00, ...latin1.encode('PNG'), 0x03, 0x00, ...fakePng]);
      final tag = id3Tag(2, [tt2, pic]);
      final parsed = Id3v2Codec.parse(tag).tag;
      expect(parsed.version, '2.3');
      expect(parsed.meta['convertedFrom22'], isTrue);
      expect((parsed.firstWhere((f) => f.id == 'TIT2')!.value as TextValue).values,
          ['Old Title']);
      final cover = (parsed.firstWhere((f) => f.id == 'APIC')!.value as PictureValue).cover;
      expect(cover.mime, 'image/png');
      expect(cover.data, fakePng);
    });

    test('v2.3 压缩帧（zlib）', () {
      final payload = [0x00, ...latin1.encode('Compressed Title')];
      final z = ZLibCodec().encode(payload);
      final w = ByteWriter();
      w.u32be(payload.length);
      w.bytes(z);
      final f = id3FrameV23('TIT2', w.toBytes(), 0x0080);
      final tag = id3Tag(3, [f]);
      final parsed = Id3v2Codec.parse(tag).tag;
      expect((parsed.firstWhere((f) => f.id == 'TIT2')!.value as TextValue).values,
          ['Compressed Title']);
    });

    test('v2.3 整标签 unsynchronisation 逐帧反转义', () {
      // 存储形态：latin1 文本 "A\u00FFB" 中的 FF 被转义为 FF 00
      final raw = id3FrameV23('TIT2', [0x00, 0x41, 0xFF, 0x00, 0x42]);
      final tag = id3Tag(3, [raw], flags: 0x80);
      final parsed = Id3v2Codec.parse(tag).tag;
      expect((parsed.firstWhere((f) => f.id == 'TIT2')!.value as TextValue).values,
          ['A\u00FFB']);
    });

    test('损坏标签抛 CorruptFile / UnsupportedFile', () {
      final badSyncsafe =
          Uint8List.fromList([0x49, 0x44, 0x33, 0x03, 0, 0, 0x7F, 0x7F, 0x7F, 0x7F]);
      expect(() => Id3v2Codec.parse(badSyncsafe), throwsA(isA<CorruptFile>()));
      final truncated = Uint8List.fromList([0x49, 0x44, 0x33, 0x03, 0, 0, 0, 0, 0x10, 0]);
      expect(() => Id3v2Codec.parse(truncated), throwsA(isA<CorruptFile>()));
      final badVersion = Uint8List.fromList([0x49, 0x44, 0x33, 0x09, 0, 0, 0, 0, 0, 0]);
      expect(() => Id3v2Codec.parse(badVersion), throwsA(isA<UnsupportedFile>()));
      // 帧尺寸越界
      final w = ByteWriter();
      w.bytes(latin1.encode('TIT2'));
      w.u32be(999);
      w.u16be(0);
      final overflowing = id3Tag(3, [w.toBytes()]);
      expect(() => Id3v2Codec.parse(overflowing), throwsA(isA<CorruptFile>()));
    });

    test('tagLengthFromHeader 计算含 footer 的长度并校验越界', () {
      final w = ByteWriter();
      w.bytes([0x49, 0x44, 0x33, 0x04, 0, 0x10]); // v2.4 + footer 标志
      writeSyncsafe(w, 100);
      w.zeros(4);
      final head = w.toBytes().sublist(0, 10);
      expect(Id3v2Codec.tagLengthFromHeader(head, fileLength: 1000), 10 + 100 + 10);
      expect(() => Id3v2Codec.tagLengthFromHeader(head, fileLength: 50),
          throwsA(isA<CorruptFile>()));
      expect(Id3v2Codec.tagLengthFromHeader(Uint8List.fromList([1, 2, 3])), isNull);
    });
  });
}
