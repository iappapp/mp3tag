import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mp3tag/core/encodings.dart';

void main() {
  test('UTF-16 往返（BOM 大端/小端、中文、代理对）', () {
    const s = '标题 Title 周杰伦 😀';
    final be = encodeUtf16(s, bigEndian: true, bom: true);
    final le = encodeUtf16(s, bigEndian: false, bom: true);
    expect(decodeUtf16WithBom(be), s);
    expect(decodeUtf16WithBom(le), s);
    expect(decodeUtf16(encodeUtf16(s, bigEndian: true), bigEndian: true), s);
    expect(decodeUtf16(encodeUtf16(s, bigEndian: false), bigEndian: false), s);
  });

  test('CP1252 扩展字符编解码', () {
    final bytes = tryEncodeCp1252('€ – “x” ©');
    expect(bytes, isNotNull);
    expect(decodeCp1252(bytes!), '€ – “x” ©');
    expect(tryEncodeCp1252('中文'), isNull);
    expect(isCp1252Encodable('Café'), isTrue);
    expect(isLatin1('Café'), isTrue);
    expect(isLatin1('中文'), isFalse);
  });

  test('Latin-1 有损编码只替换非 Latin-1 字符', () {
    final out = encodeLatin1Lossy('A中B');
    expect(out, [0x41, 0x3F, 0x42]);
  });

  test('zlib 可经 dart:io 解码', () {
    final payload = utf8.encode('hello' * 100);
    final z = ZLibCodec().encode(payload);
    expect(ZLibCodec().decode(z), payload);
  });
}
