import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

/// Why a file was not taken as a reading font.
enum FontProblem { webFont, notAFont, tooLarge, unreadable }

class FontProblemException implements Exception {
  const FontProblemException(this.problem);

  final FontProblem problem;

  @override
  String toString() => 'font: ${problem.name}';
}

/// What a font file says about itself.
typedef FontNames = ({String family, String style});

/// One family the reader added: its real name and the files that make it up.
class UserFont {
  const UserFont(this.name, this.files, this.styles);

  final String name;
  final List<File> files;
  final List<String> styles;
}

/// The reading fonts added to this device, kept as copies under
/// `<data dir>/fonts`. Never synced.
class UserFonts {
  UserFonts(Directory dataDir)
      : directory = Directory(p.join(dataDir.path, folderName));

  static const folderName = 'fonts';

  /// Far above any text face, and small enough to load while a book opens.
  static const maxBytes = 30 * 1024 * 1024;

  final Directory directory;

  /// Families already handed to the engine, which cannot take them back.
  static final _loaded = <String>{};

  /// The families here, by name. A file that no longer reads as a font is
  /// left out.
  Future<List<UserFont>> list() async {
    if (!await directory.exists()) return const [];
    final byFamily = <String, List<(File, String)>>{};
    final files = [
      await for (final e in directory.list())
        if (e is File) e,
    ]..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      try {
        final names = await readNames(file);
        (byFamily[names.family] ??= []).add((file, names.style));
      } catch (_) {
        // Damaged on disk.
      }
    }
    return [
      for (final name in byFamily.keys.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())))
        UserFont(
          name,
          [for (final (file, _) in byFamily[name]!) file],
          [for (final (_, style) in byFamily[name]!) style]..sort(),
        ),
    ];
  }

  /// Copies [source] in and returns the family it belongs to. A file of the
  /// same family and style replaces the one already here.
  ///
  /// Throws [FontProblemException].
  Future<String> add(File source) async {
    final names = await readNames(source);
    await directory.create(recursive: true);
    final replaced = <File>[];
    await for (final e in directory.list()) {
      if (e is! File) continue;
      try {
        if (await readNames(e) == names) replaced.add(e);
      } catch (_) {}
    }
    final head = await source.openRead(0, 4).expand((b) => b).toList();
    final ext = String.fromCharCodes(head) == 'OTTO' ? 'otf' : 'ttf';
    await source.copy(p.join(directory.path, '${const Uuid().v4()}.$ext'));
    for (final old in replaced) {
      await old.delete();
    }
    return names.family;
  }

  Future<void> remove(String name) async {
    for (final font in await list()) {
      if (font.name != name) continue;
      for (final file in font.files) {
        await file.delete();
      }
    }
  }

  /// Hands [name]'s files to the engine and returns the family to put in a
  /// `TextStyle`, or null when it is missing or cannot be used. Never throws:
  /// a book has to open whatever is wrong with a font.
  Future<String?> load(String name) async {
    try {
      final font = (await list()).where((f) => f.name == name).firstOrNull;
      if (font == null) return null;
      // Changes with the files, so a removed weight is not remembered.
      final family = 'user:$name:'
          '${Object.hashAll([for (final f in font.files) p.basename(f.path)])}';
      if (_loaded.contains(family)) return family;
      final loader = FontLoader(family);
      for (final file in font.files) {
        final bytes = await file.readAsBytes();
        loader.addFont(Future.value(ByteData.sublistView(bytes)));
      }
      await loader.load().timeout(const Duration(seconds: 5));
      _loaded.add(family);
      return family;
    } catch (_) {
      return null;
    }
  }

  /// Checks that [file] is a whole TrueType or OpenType font and reads its
  /// family and style from the `name` table, without reading the rest.
  ///
  /// Throws [FontProblemException].
  static Future<FontNames> readNames(File file) async {
    RandomAccessFile? raf;
    try {
      final opened = raf = await file.open();
      final length = await opened.length();
      if (length > maxBytes) {
        throw const FontProblemException(FontProblem.tooLarge);
      }
      Future<ByteData> read(int offset, int count) async {
        if (offset < 0 || count < 0 || offset + count > length) {
          throw const FontProblemException(FontProblem.notAFont);
        }
        await opened.setPosition(offset);
        return ByteData.sublistView(await opened.read(count));
      }

      final header = await read(0, 12);
      final magic = header.getUint32(0);
      // "wOFF" and "wOF2".
      if (magic == 0x774F4646 || magic == 0x774F4632) {
        throw const FontProblemException(FontProblem.webFont);
      }
      // TrueType, "OTTO" and Apple's "true". Collections are not taken.
      if (magic != 0x00010000 && magic != 0x4F54544F && magic != 0x74727565) {
        throw const FontProblemException(FontProblem.notAFont);
      }
      final count = header.getUint16(4);
      final directory = await read(12, count * 16);
      final tables = <String, (int, int)>{};
      for (var i = 0; i < count; i++) {
        final at = i * 16;
        final tag = String.fromCharCodes(
            [for (var j = 0; j < 4; j++) directory.getUint8(at + j)]);
        final offset = directory.getUint32(at + 8);
        final size = directory.getUint32(at + 12);
        // A table past the end means a file cut short.
        if (offset + size > length) {
          throw const FontProblemException(FontProblem.notAFont);
        }
        tables[tag] = (offset, size);
      }
      final name = tables['name'];
      if (name == null ||
          !tables.containsKey('cmap') ||
          !tables.containsKey('head') ||
          !['glyf', 'CFF ', 'CFF2'].any(tables.containsKey)) {
        throw const FontProblemException(FontProblem.notAFont);
      }
      return _namesFrom(await read(name.$1, name.$2));
    } on FontProblemException {
      rethrow;
    } on FileSystemException {
      throw const FontProblemException(FontProblem.unreadable);
    } catch (_) {
      throw const FontProblemException(FontProblem.notAFont);
    } finally {
      await raf?.close();
    }
  }

  static FontNames _namesFrom(ByteData table) {
    final count = table.getUint16(2);
    final strings = table.getUint16(4);
    // Best text per name id: a Windows English record beats the others.
    final found = <int, (int, String)>{};
    for (var i = 0; i < count; i++) {
      final at = 6 + i * 12;
      final platform = table.getUint16(at);
      final language = table.getUint16(at + 4);
      final id = table.getUint16(at + 6);
      if (id != 1 && id != 2 && id != 16 && id != 17) continue;
      final size = table.getUint16(at + 8);
      final start = strings + table.getUint16(at + 10);
      if (start + size > table.lengthInBytes) continue;
      final String text;
      if (platform == 1) {
        text = String.fromCharCodes(
            [for (var j = 0; j < size; j++) table.getUint8(start + j)]);
      } else {
        text = String.fromCharCodes(
            [for (var j = 0; j + 1 < size; j += 2) table.getUint16(start + j)]);
      }
      final rank = platform == 3 && language == 0x409 ? 2 : (platform == 1 ? 0 : 1);
      final clean = text.replaceAll('\u0000', '').trim();
      if (clean.isEmpty) continue;
      if (rank > (found[id]?.$1 ?? -1)) found[id] = (rank, clean);
    }
    // 16 and 17 name the whole family; 1 and 2 split it into groups of four.
    final family = found[16]?.$2 ?? found[1]?.$2;
    if (family == null) {
      throw const FontProblemException(FontProblem.notAFont);
    }
    return (family: family, style: found[17]?.$2 ?? found[2]?.$2 ?? 'Regular');
  }
}
