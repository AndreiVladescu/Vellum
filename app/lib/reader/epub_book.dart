import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../data/language.dart';
import '../l10n/gen/app_localizations.dart';
import 'html_entities.dart';

/// One spine entry of an EPUB: its display [title] and the chapter's XHTML,
/// with images inlined as data URIs so it renders self-contained.
class EpubChapter {
  const EpubChapter({required this.title, required this.html});

  /// The title the book gives this chapter, or empty when it gives none —
  /// which is for [titleOf] to name, in the reader's language.
  final String title;
  final String html;

  /// [title], or "Chapter N" when the book has none. [index] is zero-based.
  String titleOf(L10n l10n, int index) =>
      title.trim().isEmpty ? l10n.readerChapterTitle(index + 1) : title;

  /// The chapter's visible text, with markup removed and whitespace collapsed.
  ///
  /// The anchor for EPUB annotations (plan 5 #22): highlight offsets are indices
  /// into *this* string, so it has to be derived deterministically from [html]
  /// and nothing else. That also makes it the dependency the locator's version
  /// number protects — change this function and old offsets shift, which is why
  /// `resolveOffsets` re-finds a highlight by its quoted text.
  ///
  /// Not cached on the instance: chapters are already cached per book
  /// ([EpubBook.openCached]) and a highlight touches one chapter at a time.
  String get plainText => stripHtml(html);
}

/// A document's `<title>`, open and close, or the empty `<title/>`. The words
/// are the document's name, not part of its page: they are neither shown nor
/// counted as text.
final htmlTitle = RegExp(
  r'<title\b[^>]*/>|<title\b[^>]*>.*?</title\s*>',
  caseSensitive: false,
  dotAll: true,
);

/// Strips tags, drops `<script>`/`<style>` bodies and the `<title>`, decodes entities
/// ([decodeHtmlEntities]) and collapses whitespace.
///
/// Deliberately small and self-contained rather than a parse: it must produce
/// the *same* string for the same input on every platform and across app
/// versions, because annotation offsets are measured against it.
String stripHtml(String html) {
  final withoutScripts = html.replaceAll(
    RegExp(r'<(script|style)[^>]*>.*?</\1>',
        caseSensitive: false, dotAll: true),
    ' ',
  ).replaceAll(htmlTitle, ' ');
  // Block-level ends become spaces so words don't run together.
  final spaced = withoutScripts
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
      .replaceAll(
          RegExp(r'</(p|div|h[1-6]|li|tr|blockquote)>', caseSensitive: false),
          ' ');
  final text = spaced.replaceAll(RegExp(r'<[^>]*>'), '');
  return decodeHtmlEntities(text)
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// [href] with its percent escapes decoded.
///
/// Not `Uri.decodeComponent`, which throws on a `%` that starts no escape:
/// books do name a file `100%.xhtml` and link to it just so, and one such
/// link would keep the whole book shut. That `%` is only a character.
String _unescapeHref(String href) => href.replaceAllMapped(
      RegExp(r'(?:%[0-9A-Fa-f]{2})+'),
      (m) => utf8.decode(
        [
          for (var i = 1; i < m[0]!.length; i += 3)
            int.parse(m[0]!.substring(i, i + 2), radix: 16),
        ],
        allowMalformed: true,
      ),
    );

/// Every [name] element under [node], whatever namespace prefix it is written
/// with: a package file may say `<opf:item>` as well as `<item>`.
Iterable<XmlElement> _all(XmlNode node, String name) =>
    node.findAllElements(name, namespaceUri: '*');

/// A parsed EPUB. An EPUB is a zip: `META-INF/container.xml` names the OPF
/// package file, whose `<manifest>` lists resources and `<spine>` gives the
/// reading order. Vellum parses just enough of that to page through chapters —
/// no external renderer package, so the dependency surface stays small.
class EpubBook {
  const EpubBook({required this.title, required this.chapters, this.language});

  final String? title;
  final List<EpubChapter> chapters;

  /// The package's `dc:language` (a BCP-47 tag such as `en` or `fr-CA`), when it
  /// names one. Read aloud takes its voice's language from it.
  final String? language;

  // A tiny LRU of parsed books, keyed by book id: parsing (zip + XML + base64
  // image inlining) is slow for a big EPUB, and reopening is common.
  static final Map<String, EpubBook> _cache = {};
  static const _cacheLimit = 2;

  /// Parses [file] off the UI isolate (so a big EPUB doesn't jank the open
  /// animation) and memoizes the result by [bookId]. A cache hit returns
  /// synchronously-fast without touching disk.
  static Future<EpubBook> openCached(String bookId, File file) async {
    final hit = _cache.remove(bookId);
    if (hit != null) {
      _cache[bookId] = hit; // re-insert to mark most-recently used
      return hit;
    }
    // Capture a plain path string (trivially sendable) and reopen inside the
    // isolate; EpubBook holds only strings, so it ships back cheaply.
    final path = file.path;
    final book = await Isolate.run(() => EpubBook.open(File(path)));
    _cache[bookId] = book;
    while (_cache.length > _cacheLimit) {
      _cache.remove(_cache.keys.first); // evict the oldest
    }
    return book;
  }

  /// Drops a book's cached parse (its EPUB was attached anew or deleted).
  static void invalidateCache(String bookId) => _cache.remove(bookId);

  static Future<EpubBook> open(File file) async {
    final archive = ZipDecoder().decodeBytes(await file.readAsBytes());
    final byPath = {
      for (final f in archive.files)
        if (f.isFile) p.posix.normalize(f.name): f,
    };
    Uint8List? read(String path) => byPath[p.posix.normalize(path)]?.content;
    String? readText(String path) {
      final bytes = read(path);
      return bytes == null ? null : utf8.decode(bytes, allowMalformed: true);
    }

    // container.xml -> the OPF package file.
    final container = readText('META-INF/container.xml'); // i18n-ignore
    if (container == null) {
      throw const FormatException('not an EPUB: missing container.xml');
    }
    final opfPath = _all(XmlDocument.parse(container), 'rootfile')
        .first
        .getAttribute('full-path');
    final opfText = opfPath == null ? null : readText(opfPath);
    if (opfPath == null || opfText == null) {
      throw const FormatException('not an EPUB: missing package file');
    }
    final opf = XmlDocument.parse(opfText);
    final opfDir = p.posix.dirname(opfPath);
    String resolve(String base, String href) => p.posix
        .normalize(p.posix.join(base, _unescapeHref(href.split('#').first)));

    final bookTitle = opf
        .findAllElements('dc:title')
        .map((e) => e.innerText.trim())
        .where((t) => t.isNotEmpty)
        .firstOrNull;

    final bookLanguage = opf
        .findAllElements('dc:language')
        .map((e) => e.innerText.trim())
        .where((t) => t.isNotEmpty)
        .firstOrNull;

    // Manifest: id -> (absolute path, media type); spine: ordered idrefs.
    final items = <String, ({String path, String type})>{};
    for (final item in _all(opf, 'item')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      if (id == null || href == null) continue;
      items[id] = (
        path: resolve(opfDir, href),
        type: item.getAttribute('media-type') ?? '',
      );
    }
    final spine = _all(opf, 'spine').firstOrNull;
    final chapterPaths = <String>[
      if (spine != null)
        for (final ref in _all(spine, 'itemref'))
          if (items[ref.getAttribute('idref')] case final item?) item.path,
    ];

    // Chapter titles from the EPUB2 NCX or EPUB3 nav doc, when present.
    final titles = _chapterTitles(opf, items, spine, readText, resolve);

    final chapters = <EpubChapter>[];
    for (final path in chapterPaths) {
      final html = readText(path);
      if (html == null) continue;
      chapters.add(EpubChapter(
        title: titles[path] ?? '',
        html: _inlineImages(html, p.posix.dirname(path), read, resolve),
      ));
    }
    if (chapters.isEmpty) {
      throw const FormatException('EPUB has no readable chapters');
    }
    return EpubBook(
        title: bookTitle, chapters: chapters, language: bookLanguage);
  }

  /// The language the EPUB says it is in, as [languageCode] writes it, or null.
  /// Of several, the first. Reads the list of contents and the package file, not
  /// the book, so it is quick on any size of file. Never throws.
  static String? languageIn(String path) {
    InputFileStream? input;
    try {
      final archive = ZipDecoder().decodeStream(input = InputFileStream(path));
      final files = {
        for (final f in archive.files)
          if (f.isFile) p.posix.normalize(f.name): f,
      };
      XmlDocument? xml(String? name) {
        final bytes = name == null ? null : files[p.posix.normalize(name)]?.content;
        return bytes == null
            ? null
            : XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
      }

      final container = xml('META-INF/container.xml'); // i18n-ignore
      final opf = container == null
          ? null
          : xml(_all(container, 'rootfile').firstOrNull?.getAttribute('full-path'));
      if (opf == null) return null;
      return firstLanguage(_all(opf, 'language').map((e) => e.innerText));
    } catch (_) {
      return null;
    } finally {
      input?.closeSync();
    }
  }

  /// The EPUB's declared cover-image bytes, or null when it declares none.
  /// Reads only the container + OPF manifest (EPUB3 `properties="cover-image"`,
  /// else the EPUB2 `<meta name="cover" content="id"/>` convention) and one zip
  /// entry — no chapter parsing, no renderer. Best-effort: any parse failure
  /// returns null.
  static Future<Uint8List?> coverBytes(File file) async {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(await file.readAsBytes());
    } catch (_) {
      return null;
    }
    final byPath = {
      for (final f in archive.files)
        if (f.isFile) p.posix.normalize(f.name): f,
    };
    Uint8List? read(String path) => byPath[p.posix.normalize(path)]?.content;
    String? readText(String path) {
      final bytes = read(path);
      return bytes == null ? null : utf8.decode(bytes, allowMalformed: true);
    }

    final container = readText('META-INF/container.xml'); // i18n-ignore
    if (container == null) return null;
    String? opfPath;
    for (final rf in _all(XmlDocument.parse(container), 'rootfile')) {
      opfPath = rf.getAttribute('full-path');
      if (opfPath != null) break;
    }
    final opfText = opfPath == null ? null : readText(opfPath);
    if (opfPath == null || opfText == null) return null;
    final opf = XmlDocument.parse(opfText);
    final opfDir = p.posix.dirname(opfPath);
    String resolve(String href) => p.posix.normalize(
        p.posix.join(opfDir, _unescapeHref(href.split('#').first)));

    // EPUB3: the manifest item flagged properties="cover-image".
    String? coverHref;
    for (final item in _all(opf, 'item')) {
      final props = (item.getAttribute('properties') ?? '').split(RegExp(r'\s+'));
      if (props.contains('cover-image')) {
        coverHref = item.getAttribute('href');
        break;
      }
    }
    // EPUB2: <meta name="cover" content="<id>"/> -> that manifest item's href.
    if (coverHref == null) {
      String? coverId;
      for (final meta in _all(opf, 'meta')) {
        if (meta.getAttribute('name') == 'cover') {
          coverId = meta.getAttribute('content');
          break;
        }
      }
      if (coverId != null) {
        for (final item in _all(opf, 'item')) {
          if (item.getAttribute('id') == coverId) {
            coverHref = item.getAttribute('href');
            break;
          }
        }
      }
    }
    if (coverHref == null) return null;
    return read(resolve(coverHref));
  }

  /// Chapter path -> human title, from the NCX (`<navPoint>`) or the EPUB3
  /// nav document (`<nav>` links). Best-effort; absent entries fall back to
  /// "Chapter N".
  static Map<String, String> _chapterTitles(
    XmlDocument opf,
    Map<String, ({String path, String type})> items,
    XmlElement? spine,
    String? Function(String) readText,
    String Function(String, String) resolve,
  ) {
    final titles = <String, String>{};
    // EPUB3: the manifest item with properties="nav".
    for (final item in _all(opf, 'item')) {
      if (!(item.getAttribute('properties') ?? '').contains('nav')) continue;
      final entry = items[item.getAttribute('id')];
      final text = entry == null ? null : readText(entry.path);
      if (text == null) continue;
      final navDir = p.posix.dirname(entry!.path);
      for (final a in _all(XmlDocument.parse(text), 'a')) {
        final href = a.getAttribute('href');
        final label = a.innerText.trim();
        if (href != null && label.isNotEmpty) {
          titles.putIfAbsent(resolve(navDir, href), () => label);
        }
      }
      return titles;
    }
    // EPUB2: the NCX named by <spine toc="...">.
    final ncxEntry = items[spine?.getAttribute('toc')];
    final ncxText = ncxEntry == null ? null : readText(ncxEntry.path);
    if (ncxText != null) {
      final ncxDir = p.posix.dirname(ncxEntry!.path);
      for (final point in _all(XmlDocument.parse(ncxText), 'navPoint')) {
        final label =
            _all(point, 'text').map((e) => e.innerText.trim()).firstOrNull;
        final src = _all(point, 'content').firstOrNull?.getAttribute('src');
        if (label != null && label.isNotEmpty && src != null) {
          titles.putIfAbsent(resolve(ncxDir, src), () => label);
        }
      }
    }
    return titles;
  }

  /// Replaces `src` / `xlink:href` references to archive-local images with
  /// data URIs, so the rendered HTML needs no resolver.
  static String _inlineImages(
    String html,
    String chapterDir,
    Uint8List? Function(String) read,
    String Function(String, String) resolve,
  ) {
    const mimes = {
      '.jpg': 'image/jpeg',
      '.jpeg': 'image/jpeg',
      '.png': 'image/png',
      '.gif': 'image/gif',
      '.webp': 'image/webp',
      '.svg': 'image/svg+xml',
    };
    return html.replaceAllMapped(
      RegExp(r'''(src|xlink:href)\s*=\s*["']([^"']+)["']'''),
      (m) {
        final href = m[2]!;
        if (href.startsWith('data:') || href.contains('://')) return m[0]!;
        final mime = mimes[p.posix.extension(href).toLowerCase()];
        final bytes = mime == null ? null : read(resolve(chapterDir, href));
        if (bytes == null) return m[0]!;
        return '${m[1]}="data:$mime;base64,${base64Encode(bytes)}"';
      },
    );
  }
}
