import 'package:flutter_test/flutter_test.dart';
import 'package:todolistclient/app/docx_sample.dart';

void main() {
  test('手写 docx 是合法 zip 且含必需条目', () async {
    final bytes = minimalDocx('hello');
    expect(bytes.length, greaterThan(500));
    // 本地文件头魔数 PK\x03\x04
    expect(bytes.sublist(0, 4), [0x50, 0x4b, 0x03, 0x04]);
    // 中央目录结束记录 PK\x05\x06 必须在尾部
    final tail = bytes.sublist(bytes.length - 22);
    expect(tail.sublist(0, 4), [0x50, 0x4b, 0x05, 0x06]);

    // 四个必需条目都要出现
    final text = String.fromCharCodes(bytes);
    for (final name in [
      '[Content_Types].xml',
      '_rels/.rels',
      'word/document.xml',
      'word/_rels/document.xml.rels',
    ]) {
      expect(text.contains(name), isTrue, reason: '缺少 $name');
    }
  });

  test('同一输入产出确定结果', () async {
    expect(minimalDocx('a'), minimalDocx('a'));
  });
}
