import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

/// Writes a small EPUB 2 to [dir]: one content document at [chapterPath]
/// holding [body], listed [chapters] times in the spine. [chapterHref] is how the
/// package file links to it, when that is not the path as it stands.
///
/// [opfPrefix] (`'opf:'`) puts the package file's elements in a named
/// namespace, which is as valid as the default one most books use.
File writeTinyEpub(
  Directory dir, {
  String name = 'tiny.epub',
  String chapterPath = 'ch1.xhtml',
  String? chapterHref,
  String head = '',
  String body = '<p>Hello.</p>',
  int chapters = 1,
  String opfPrefix = '',
  List<String> languages = const [],
}) {
  final archive = Archive();
  void add(String path, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  final href = chapterHref ?? chapterPath;
  final o = opfPrefix;
  final ns = o.isEmpty ? 'xmlns' : 'xmlns:${o.substring(0, o.length - 1)}';
  add(
      'META-INF/container.xml',
      '<?xml version="1.0"?>'
          '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
          '<rootfiles><rootfile full-path="content.opf"/></rootfiles>'
          '</container>');
  add(
      'content.opf',
      '<?xml version="1.0"?>'
          '<${o}package $ns="http://www.idpf.org/2007/opf" version="2.0">'
          '<${o}metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
          '${[for (final l in languages) '<dc:language>$l</dc:language>'].join()}'
          '</${o}metadata>'
          '<${o}manifest>'
          '<${o}item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
          '<${o}item id="c1" href="$href" media-type="application/xhtml+xml"/>'
          '</${o}manifest>'
          '<${o}spine toc="ncx">${'<${o}itemref idref="c1"/>' * chapters}</${o}spine>'
          '</${o}package>');
  add(
      'toc.ncx',
      '<?xml version="1.0"?>'
          '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap><navPoint>'
          '<navLabel><text>The Beginning</text></navLabel>'
          '<content src="$href"/></navPoint></navMap></ncx>');
  add(chapterPath, '<html><head>$head</head><body>$body</body></html>');
  return File(p.join(dir.path, name))
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}
