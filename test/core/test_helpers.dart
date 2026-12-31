import 'dart:convert';
import 'dart:typed_data';

import 'package:mp3tag/core/binio.dart';
import 'package:mp3tag/core/encodings.dart';

Uint8List cat(List<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.toBytes();
}

Uint8List box(String type, List<int> body) {
  final w = ByteWriter();
  w.u32be(8 + body.length);
  w.bytes(encodeLatin1Lossy(type));
  w.bytes(body);
  return w.toBytes();
}

// ---- ID3v2 ----

Uint8List id3FrameV23(String id, List<int> payload, [int flags = 0]) {
  final w = ByteWriter();
  w.bytes(latin1.encode(id));
  w.u32be(payload.length);
  w.u16be(flags);
  w.bytes(payload);
  return w.toBytes();
}

Uint8List id3FrameV24(String id, List<int> payload) {
  final w = ByteWriter();
  w.bytes(latin1.encode(id));
  writeSyncsafe(w, payload.length);
  w.u16be(0);
  w.bytes(payload);
  return w.toBytes();
}

Uint8List id3FrameV22(String id, List<int> payload) {
  final w = ByteWriter();
  w.bytes(latin1.encode(id));
  w.u8((payload.length >> 16) & 0xFF);
  w.u8((payload.length >> 8) & 0xFF);
  w.u8(payload.length & 0xFF);
  w.bytes(payload);
  return w.toBytes();
}

Uint8List id3Tag(int major, List<List<int>> frames, {int padding = 0, int flags = 0}) {
  final body = cat(frames);
  final w = ByteWriter();
  w.bytes([0x49, 0x44, 0x33, major, 0, flags]);
  writeSyncsafe(w, body.length + padding);
  w.bytes(body);
  w.zeros(padding);
  return w.toBytes();
}

// ---- FLAC ----

Uint8List flacBlock(int type, List<int> data, {required bool last}) {
  final w = ByteWriter();
  w.u8((last ? 0x80 : 0) | type);
  w.u24be(data.length);
  w.bytes(data);
  return w.toBytes();
}

Uint8List makeFlac({List<int>? audio, Uint8List? extraBlock}) {
  final w = ByteWriter();
  w.bytes(latin1.encode('fLaC'));
  w.bytes(flacBlock(0, Uint8List(34), last: false));
  if (extraBlock != null) w.bytes(extraBlock);
  w.bytes(flacBlock(1, Uint8List(32), last: true));
  w.bytes(audio ?? const [0xFF, 0xF8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
  return w.toBytes();
}

// ---- MP4 ----

Uint8List dataAtom(int type, List<int> data) {
  final w = ByteWriter();
  w.u32be(16 + data.length);
  w.bytes(latin1.encode('data'));
  w.u32be(type);
  w.u32be(0);
  w.bytes(data);
  return w.toBytes();
}

Uint8List ilstItem(String name, List<int> dataAtomBytes) => box(name, dataAtomBytes);

const List<int> mp4MdatPayload = [0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7];

Uint8List _stcoBox(int offset) {
  final w = ByteWriter();
  w.u32be(0); // version/flags
  w.u32be(1); // count
  w.u32be(offset);
  return box('stco', w.toBytes());
}

Uint8List _moovBox(int stcoOffset, {Uint8List? ilst}) {
  final stbl = box('stbl', _stcoBox(stcoOffset));
  final minf = box('minf', stbl);
  final mdia = box('mdia', minf);
  final trak = box('trak', mdia);
  if (ilst == null) return box('moov', trak);
  final meta = box('meta', cat([
    [0, 0, 0, 0],
    box('hdlr', Uint8List(25)),
    ilst,
  ]));
  final udta = box('udta', meta);
  return box('moov', cat([trak, udta]));
}

Uint8List makeMp4({bool moovFirst = true, Uint8List? ilst}) {
  final ftyp = box('ftyp', [
    ...latin1.encode('M4A '),
    0, 0, 0, 0,
    ...latin1.encode('isom'),
    ...latin1.encode('M4A '),
  ]);
  final probe = _moovBox(0, ilst: ilst);
  final mdat = box('mdat', mp4MdatPayload);
  if (moovFirst) {
    final mdatPayloadOffset = ftyp.length + probe.length + 8;
    final moov = _moovBox(mdatPayloadOffset, ilst: ilst);
    return cat([ftyp, moov, mdat]);
  } else {
    final mdatPayloadOffset = ftyp.length + 8;
    final moov = _moovBox(mdatPayloadOffset, ilst: ilst);
    return cat([ftyp, mdat, moov]);
  }
}

// ---- 图片 ----

final Uint8List fakePng = cat([
  [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
  // IHDR: length 13, 'IHDR', width=2, height=3
  [0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 0, 2, 0, 0, 0, 3, 8, 2, 0, 0, 0, 0, 0, 0, 0],
  List.generate(40, (i) => (i * 7) & 0xFF),
]);

final Uint8List fakeJpeg = cat([
  [0xFF, 0xD8, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x03, 0x00, 0x02, 0x01, 0x01, 0x11, 0x00, 0xFF, 0xD9],
  List.generate(32, (i) => (0x30 + i) & 0xFF),
]);

// ---- 辅助 ----

Uint8List utf16leWithBom(String s) => encodeUtf16(s, bigEndian: false, bom: true);
Uint8List utf16beWithBom(String s) => encodeUtf16(s, bigEndian: true, bom: true);
