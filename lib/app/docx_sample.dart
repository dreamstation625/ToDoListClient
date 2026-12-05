import 'dart:convert';
import 'dart:typed_data';

/// 最小可用的 docx 构造。
///
/// 为什么不用 `archive` 包：它在 pubspec.lock 里是 transitive 依赖，直接
/// import 属于隐式依赖，将来谁调整依赖树就可能突然编译不过。为一个自检
/// 样本增加直接依赖也不划算。
///
/// 这里手写 zip 的 stored 模式（不压缩，method=0）。docx 必须是合法 zip，
/// LibreOffice 才肯打开；而 zip 的 stored 结构足够简单，几十行就能写对，
/// 且不需要任何外部包。校验值（CRC32）必须算对，否则 LibreOffice 会判定
/// 归档损坏。

/// 生成一份内容极简但结构合法的 .docx。
///
/// 只包含 Word 必需的四件：`[Content_Types].xml`、`_rels/.rels`、
/// `word/document.xml`、`word/_rels/document.xml.rels`。少任何一个，
/// Word/LibreOffice 都会报「无法打开」。
Uint8List minimalDocx(String text) {
  final files = <String, List<int>>{
    '[Content_Types].xml': utf8.encode(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
      '</Types>',
    ),
    '_rels/.rels': utf8.encode(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
      '</Relationships>',
    ),
    'word/document.xml': utf8.encode(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:body><w:p><w:r><w:t>${_escapeXml(text)}</w:t></w:r></w:p></w:body>'
      '</w:document>',
    ),
    'word/_rels/document.xml.rels': utf8.encode(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>',
    ),
  };

  final entries = <_ZipEntry>[];
  var offset = 0;
  for (final e in files.entries) {
    final name = utf8.encode(e.key);
    final data = e.value;
    final crc = _crc32(data);
    entries.add(_ZipEntry(name, data, crc, offset));
    offset += 30 + name.length + data.length;
  }

  final out = BytesBuilder(copy: false);
  // 本地文件头 + 数据。
  for (final e in entries) {
    out.add(_u32(0x04034b50));
    out.add(_u16(10)); // version needed
    out.add(_u16(0)); // flags
    out.add(_u16(0)); // method: stored
    out.add(_u16(0)); // mod time
    out.add(_u16(0)); // mod date
    out.add(_u32(e.crc));
    out.add(_u32(e.data.length)); // compressed size
    out.add(_u32(e.data.length)); // uncompressed size
    out.add(_u16(e.name.length));
    out.add(_u16(0)); // extra len
    out.add(e.name);
    out.add(e.data);
  }

  // 中央目录。
  final cdStart = out.length;
  for (final e in entries) {
    out.add(_u32(0x02014b50));
    out.add(_u16(20)); // version made by
    out.add(_u16(10)); // version needed
    out.add(_u16(0)); // flags
    out.add(_u16(0)); // method
    out.add(_u16(0)); // time
    out.add(_u16(0)); // date
    out.add(_u32(e.crc));
    out.add(_u32(e.data.length));
    out.add(_u32(e.data.length));
    out.add(_u16(e.name.length));
    out.add(_u16(0)); // extra
    out.add(_u16(0)); // comment
    out.add(_u16(0)); // disk
    out.add(_u16(0)); // internal attrs
    out.add(_u32(0)); // external attrs
    out.add(_u32(e.offset));
    out.add(e.name);
  }
  final cdSize = out.length - cdStart;

  // 中央目录结束记录。
  out.add(_u32(0x06054b50));
  out.add(_u16(0)); // disk
  out.add(_u16(0)); // cd start disk
  out.add(_u16(entries.length));
  out.add(_u16(entries.length));
  out.add(_u32(cdSize));
  out.add(_u32(cdStart));
  out.add(_u16(0)); // comment len

  return out.takeBytes();
}

class _ZipEntry {
  _ZipEntry(this.name, this.data, this.crc, this.offset);
  final List<int> name;
  final List<int> data;
  final int crc;
  final int offset;
}

List<int> _u16(int v) => [v & 0xff, (v >> 8) & 0xff];

List<int> _u32(int v) =>
    [v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff];

String _escapeXml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

final List<int> _crcTable = _buildCrcTable();

List<int> _buildCrcTable() {
  final t = List<int>.filled(256, 0);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    t[i] = c;
  }
  return t;
}

int _crc32(List<int> data) {
  var c = 0xffffffff;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xff] ^ (c >> 8);
  }
  return (c ^ 0xffffffff) & 0xffffffff;
}
